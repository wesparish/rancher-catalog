local bit = require 'bit'
local feedback = dofile('/etc/rspamd/spam-feedback.lua')

local token
local file = io.open('/run/secrets/mailu-feedback/label-token', 'r')
if file then
  token = file:read('*l')
  file:close()
  if token then
    token = token:match('^([!-~]+)\r?$')
    if token and #token > 256 then
      token = nil
    end
  end
end

-- Match Roundcube's 256 KiB MIME limit plus the prepended envelope.
local max_size = 256 * 1024 + 1024

local function envelope_header(task, name)
  local headers = task:get_header_full(name)
  if not headers or #headers ~= 1 or headers[1].order > 2 then
    return nil
  end
  -- Authenticate the literal header, not an RFC 2047 decoded or unfolded value.
  local header = headers[1]
  local raw_value = header.raw and header.raw:match('^[^:]+:[ \t]*([!-~]+)[\r\n]*$')
  if raw_value == header.value then
    return raw_value
  end
end

local function token_matches(value)
  if not value or #value ~= #token then
    return false
  end
  local difference = 0
  for i = 1, #token do
    difference = bit.bor(difference, bit.bxor(value:byte(i), token:byte(i)))
  end
  return difference == 0
end

local function label(task, connection)
  task:set_flag('no_log')
  if not token then
    return connection:send_error(503, 'Feedback unavailable')
  end
  if task:get_size() > max_size then
    return connection:send_error(413, 'Feedback message too large')
  end
  if not task:process_message() then
    return connection:send_error(400, 'Invalid feedback message')
  end
  if not token_matches(envelope_header(task, 'X-Mailu-Feedback-Token')) then
    return connection:send_error(401, 'Unauthorized feedback')
  end
  local mailbox = feedback.mailbox(envelope_header(task, 'X-Mailu-Feedback-Account'))
  local classification = envelope_header(task, 'X-Mailu-Feedback-Label')
  if not mailbox or (classification ~= 'junk' and classification ~= 'not_junk') then
    return connection:send_error(400, 'Invalid feedback envelope')
  end
  local _, subject, text = feedback.message(task)
  if not text or not (text:find('%S') or subject:find('%S')) then
    return connection:send_error(422, 'No text for feedback')
  end
  feedback.record(task, mailbox, classification, subject, text, function(ok)
    if ok then
      connection:send_ucl({ success = true })
    else
      connection:send_error(503, 'Feedback unavailable')
    end
  end)
end

return {
  mailu_feedback = {
    label = { need_task = true, enable = true, handler = label },
  },
}
