cd /models

verify() {
  printf '%s  %s\n' "$1" "$2" | sha256sum -c -
}

while [ "$#" -gt 0 ]; do
  file="$1"
  hash="$2"
  bytes="$3"
  shift 3
  if [ -f "$file" ] && verify "$hash" "$file"; then
    continue
  fi

  part="$file.part"
  if [ -f "$part" ] && [ "$(stat -c %s "$part")" -ge "$bytes" ]; then
    if verify "$hash" "$part"; then
      mv "$part" "$file"
      continue
    fi
    rm -f "$part"
  fi

  printf 'Downloading %s\n' "$file"
  curl --fail --location --silent --show-error --retry 4 --continue-at - \
    --output "$part" "$MODEL_BASE_URL/$file"
  if ! verify "$hash" "$part"; then
    rm -f "$part"
    exit 1
  fi
  mv "$part" "$file"
done
