#!/bin/sh

# Feedback is best effort and must not expose the token, message, or response.
exec >/dev/null 2>&1
export LC_ALL=C

[ "$#" -eq 3 ] || exit 0
label=$1
account=$2
case "$label" in
    junk|not_junk) ;;
    *) exit 0 ;;
esac

localpart=${account%@*}
domain=${account##*@}
[ "$localpart" != "$account" ] && [ "${#localpart}" -le 64 ] && [ "${#account}" -le 254 ] || exit 0
case "$localpart" in
    ''|.*|*.|*..*|*[!A-Za-z0-9._+-]*) exit 0 ;;
esac
case "$domain" in
    ''|.*|*.|*..*|*[!A-Za-z0-9.-]*) exit 0 ;;
esac
while :; do
    part=${domain%%.*}
    case "$part" in
        -*|*-) exit 0 ;;
    esac
    [ "${#part}" -le 63 ] || exit 0
    [ "$part" = "$domain" ] && break
    domain=${domain#*.}
done

secret=/run/secrets/mailu-feedback/label-token
[ -r "$secret" ] || exit 0
IFS= read -r token < "$secret" || [ -n "$token" ] || exit 0
case "$token" in
    ''|*[![:graph:]]*) exit 0 ;;
esac
[ "${#token}" -le 256 ] || exit 0

[ -f "$3" ] && [ -s "$3" ] || exit 0
{
    printf 'X-Mailu-Feedback-Token: %s\r\nX-Mailu-Feedback-Account: %s\r\nX-Mailu-Feedback-Label: %s\r\n' "$token" "$account" "$label"
    head -c 262144
} < "$3" | curl --disable --noproxy '*' --silent --max-time 1.5 --connect-timeout 0.3 \
    --header 'Password: mailu' --header 'Content-Type: message/rfc822' --header 'Expect:' \
    --data-binary @- --output /dev/null \
    http://mailu-new-rspamd:11334/plugins/mailu_feedback/label
exit 0
