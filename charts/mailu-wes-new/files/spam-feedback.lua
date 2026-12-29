local cryptobox_hash = require 'rspamd_cryptobox_hash'
local http = require 'rspamd_http'
local redis = require 'lua_redis'
local util = require 'rspamd_util'
local ucl = require 'ucl'

local feedback = {}
local subject_limit, body_limit = 240, 1600
local redis_timeout, hint_timeout, record_timeout = 0.14, 0.50, 1.00
local host, port = 'bifrost.bifrost.svc.cluster.local', 8080
local endpoint = 'http://' .. host .. ':' .. port .. '/v1/embeddings'
local model_alias = 'spam-mail-embedding'
local dimensions = 256
local max_records, ttl = 100, 180 * 24 * 60 * 60
local threshold, ambiguity = 0.89, 0.04
local key_prefix = 'mailu:feedback:v1:'
local label_byte = { junk = 'J', not_junk = 'N' }
local pending, max_pending = 0, 4

local embedding_key
local file = io.open('/run/secrets/mailu-feedback/embedding-key', 'r')
if file then
  embedding_key = file:read('*l')
  file:close()
  if embedding_key then
    embedding_key = embedding_key:match('^([!-~]+)\r?$')
  end
end

local headers = embedding_key and {
  Authorization = 'Bearer ' .. embedding_key,
  -- The gateway cannot perform semantic-cache searches for embedding requests.
  ['x-bf-cache-type'] = 'semantic',
  ['x-bf-cache-no-store'] = 'true',
  ['x-bf-disable-content-logging'] = 'true',
}
-- Resolve the stable Service through Rspamd's upstream machinery rather than
-- letting request-time DNS retries extend the embedding timeout.
local upstreams = embedding_key and require('rspamd_upstream_list').create(rspamd_config, host, port)
local redis_params = upstreams and redis.parse_redis_server('mailu_feedback')

local formatting_marks = {
  '\194\173',                      -- soft hyphen
  '\226\128[\139-\143\170-\174]',    -- zero-width and bidi marks
  '\226\129[\160-\175]',            -- word joiner and bidi isolates
  '\239\187\191',                  -- zero-width no-break space
}

local function normalize(text, limit)
  local visible
  if #text <= limit then
    visible = tostring(text)
  else
    -- Drop the final non-ASCII code point if the byte limit may have split it.
    visible = tostring(text:sub(1, limit)):gsub('[\194-\244][\128-\191]*$', '')
  end
  local total = 0
  for _, pattern in ipairs(formatting_marks) do
    local count
    visible, count = visible:gsub(pattern, '')
    total = total + count
  end
  return visible, total
end

function feedback.message(task)
  local selected
  for _, part in ipairs(task:get_text_parts() or {}) do
    if not part:is_empty() and not part:get_mimepart():is_attachment() then
      selected = part
      if not part:is_html() then
        break
      end
    end
  end
  if not selected then
    return nil
  end
  local sender, sender_marks = normalize(task:get_header('From') or '', subject_limit)
  local subject, subject_marks = normalize(task:get_subject() or '', subject_limit)
  local text = normalize(selected:get_content(), body_limit)
  return sender, subject, text, sender_marks + subject_marks
end

function feedback.mailbox(value)
  if type(value) ~= 'string' or #value > 254 then
    return nil
  end
  local user, domain = value:match('^([^@]+)@([^@]+)$')
  if not user or #user > 64 or user:find('[^A-Za-z0-9!#$%%&\'*+/=?^_`{|}~.%-]')
      or user:sub(1, 1) == '.' or user:sub(-1) == '.' or user:find('..', 1, true)
      or domain:sub(1, 1) == '.' or domain:sub(-1) == '.' or domain:find('..', 1, true) then
    return nil
  end
  for part in domain:gmatch('[^.]+') do
    if #part > 63 or part:find('[^A-Za-z0-9%-]') or part:sub(1, 1) == '-' or part:sub(-1) == '-' then
      return nil
    end
  end
  return value:lower()
end

local function valid_text(subject, text)
  return type(subject) == 'string' and #subject <= subject_limit
      and type(text) == 'string' and #text <= body_limit
      and (text:find('%S') or subject:find('%S'))
end

local function keyed_hash(value)
  return cryptobox_hash.create_specific_keyed(embedding_key, 'sha256', value)
end

local function mailbox_key(mailbox)
  return key_prefix .. keyed_hash('mailbox\0' .. mailbox):hex()
end

local function once(callback)
  return function(...)
    if callback then
      local done = callback
      callback = nil
      done(...)
    end
  end
end

local function make_redis_request(task, key, is_write, command, args, callback)
  -- Keep Bayes and other Redis users on their original timeouts.
  local finish = once(callback)
  local ok, scheduled = pcall(redis.redis_make_request, task, redis_params, key, is_write,
      finish, command, args, { timeout = redis_timeout })
  if not ok or not scheduled then
    finish(true)
  end
end

local function table_or_empty(value)
  return type(value) == 'table' and value or {}
end

local function identity_field(value)
  return type(value) == 'string' and #value <= 256 and value:match('^[A-Za-z0-9][A-Za-z0-9_.:/%-]*$')
end

local function unpack_embedding(response, reply_headers)
  if type(response) ~= 'string' or response == '' then
    return nil
  end
  local parser = ucl.parser()
  if not parser:parse_string(response) then
    return nil
  end
  local reply = table_or_empty(parser:get_object())
  local extra = table_or_empty(reply.extra_fields)
  local routing = table_or_empty(extra.routing_info)
  local key_alias = table_or_empty(routing.resolved_key_alias)
  local h = table_or_empty(reply_headers)
  if h['x-bifrost-cache-hit'] == 'true' or table_or_empty(extra.cache_debug).cache_hit == true then
    return nil
  end
  -- These are gateway-owned routing fields, not the request alias or the
  -- upstream's optional top-level model string. Prefer the physical key alias.
  local provider = h['x-bifrost-routing-info-provider'] or h['x-bifrost-provider']
      or routing.provider or extra.provider
  local model = h['x-bifrost-routing-info-alias-model-id'] or key_alias.model_id
      or h['x-bifrost-resolved-model'] or extra.resolved_model_used
      or h['x-bifrost-routing-info-model'] or routing.model
  if not identity_field(provider) or not identity_field(model)
      or model == model_alias or model:sub(-#model_alias - 1) == '/' .. model_alias then
    return nil
  end
  local data = reply.data
  local item = type(data) == 'table' and #data == 1 and data[1]
  local vector = type(item) == 'table' and item.embedding
  if type(vector) ~= 'table' or #vector == 0 then
    return nil
  end
  -- Qwen's embedding supports truncation. Shorter vectors are zero-padded
  -- for storage and each model/size combination keeps its own namespace.
  local vector_size = #vector
  local used = math.min(dimensions, vector_size)
  local norm = 0
  for i = 1, used do
    local value = vector[i]
    if type(value) ~= 'number' or value ~= value or math.abs(value) > 1e6 then
      return nil
    end
    norm = norm + value * value
  end
  if norm < 1e-12 then
    return nil
  end
  local inverse = 1 / math.sqrt(norm)
  for i = 1, used do
    vector[i] = vector[i] * inverse
  end
  for i = used + 1, dimensions do
    vector[i] = 0
  end
  -- A provider can report a more specific model/version than the route.
  local reported_model = reply.model or ''
  if reported_model ~= '' and not identity_field(reported_model) then
    return nil
  end
  local namespace = keyed_hash('model\0' .. provider .. '\0' .. model
      .. '\0' .. reported_model .. '\0' .. vector_size):bin()
  return vector, namespace
end

local function embed(task, subject, text, timeout, callback)
  if pending >= max_pending then
    return callback(nil)
  end
  local upstream = upstreams:get_upstream_round_robin()
  if not upstream then
    return callback(nil)
  end
  local body = ucl.to_format({
    model = model_alias,
    input = 'Subject: ' .. subject .. '\nBody: ' .. text,
    encoding_format = 'float',
  }, 'json-compact', true)
  local release = once(function()
    pending = pending - 1
  end)
  local finish = once(function(err, status, response, reply_headers)
    release()
    if err or status ~= 200 then
      return callback(nil)
    end
    callback(unpack_embedding(response, reply_headers))
  end)
  pending = pending + 1
  -- Rspamd may destroy a cancelled task without running its HTTP callback.
  task:get_mempool():add_destructor(release)
  local ok, scheduled = pcall(http.request, {
    url = endpoint,
    upstream = upstream,
    task = task,
    method = 'POST',
    mime_type = 'application/json',
    headers = headers,
    max_size = 128 * 1024,
    timeout = timeout,
    body = body,
    callback = finish,
  })
  if not ok or not scheduled then
    finish(true)
  end
end

-- A member contains the 32-byte excerpt digest, 32-byte model namespace,
-- a label byte, and 256 signed quantized coordinates biased by 128.
local function nearest(records, vector, namespace)
  local junk, not_junk = -1, -1
  for _, entry in ipairs(records) do
    if type(entry) == 'string' and #entry == 65 + dimensions and entry:sub(33, 64) == namespace then
      local label = entry:sub(65, 65)
      local dot, norm = 0, 0
      for i = 1, dimensions do
        local value = entry:byte(65 + i) - 128
        dot = dot + value * vector[i]
        norm = norm + value * value
      end
      if norm > 0 then
        local score = dot / math.sqrt(norm)
        if label == 'J' then
          junk = math.max(junk, score)
        elseif label == 'N' then
          not_junk = math.max(not_junk, score)
        end
      end
    end
  end
  if junk >= threshold and junk - not_junk >= ambiguity then
    return 'junk'
  elseif not_junk >= threshold and not_junk - junk >= ambiguity then
    return 'not_junk'
  end
end

local function timestamp(seconds)
  -- Use strings to preserve the precision of epoch microseconds through Redis.
  return string.format('%.0f', seconds * 1e6)
end

function feedback.hint(task, mailbox, subject, text, callback)
  mailbox = feedback.mailbox(mailbox)
  if not redis_params or not redis_params.read_servers or not mailbox or not valid_text(subject, text) then
    return callback(nil)
  end
  local key = mailbox_key(mailbox)
  make_redis_request(task, key, false, 'ZREVRANGEBYSCORE',
      { key, '+inf', '(' .. timestamp(util.get_time() - ttl), 'LIMIT', 0, max_records },
      function(err, records)
        if err or type(records) ~= 'table' or #records == 0 then
          return callback(nil)
        end
        embed(task, subject, text, hint_timeout, function(vector, namespace)
          callback(vector and nearest(records, vector, namespace))
        end)
      end)
end

-- Replace the same excerpt atomically even if the alias has since rerouted.
-- Ordering by click time prevents a slower embedding from undoing a correction.
local store_script = [[
local key, time, cutoff, member, ttl, limit = KEYS[1], ARGV[1], ARGV[2], ARGV[3], ARGV[4], tonumber(ARGV[5])
local id = string.sub(member, 1, 32)
redis.call('ZREMRANGEBYSCORE', key, '-inf', cutoff)
local existing = redis.call('ZRANGE', key, -limit, -1, 'WITHSCORES')
for i = 1, #existing, 2 do
  local old = existing[i]
  if string.sub(old, 1, 32) == id then
    if tonumber(existing[i + 1]) > tonumber(time) then
      return 1
    end
    redis.call('ZREM', key, old)
    break
  end
end
redis.call('ZADD', key, time, member)
redis.call('ZREMRANGEBYRANK', key, 0, -limit - 1)
redis.call('EXPIRE', key, ttl)
return 1
]]

function feedback.record(task, mailbox, label, subject, text, callback)
  mailbox = feedback.mailbox(mailbox)
  local code = label_byte[label]
  if not redis_params or not redis_params.write_servers or not mailbox or not code or not valid_text(subject, text) then
    return callback(false)
  end
  local clicked_at = util.get_time()
  embed(task, subject, text, record_timeout, function(vector, namespace)
    if not vector then
      return callback(false)
    end
    local sender = normalize(task:get_header('From') or '', subject_limit)
    local message_id = normalize(task:get_header('Message-ID') or '', subject_limit)
    local digest = keyed_hash('excerpt\0' .. mailbox .. '\0' .. sender .. '\0' .. message_id
        .. '\0' .. #subject .. ':' .. subject .. text):bin()
    local bytes = {}
    for i = 1, dimensions do
      bytes[i] = math.floor(vector[i] * 127 + 128.5)
    end
    local member = digest .. namespace .. code .. string.char(unpack(bytes))
    local key = mailbox_key(mailbox)
    make_redis_request(task, key, true, 'EVAL',
        { store_script, 1, key, timestamp(clicked_at), timestamp(clicked_at - ttl), member, ttl, max_records },
        function(err, result)
          callback(not err and result == 1)
        end)
  end)
end

return feedback
