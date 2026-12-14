#!/bin/bash
# Prompts for ZuneNetApi's API keys, writes Constants.Secrets.cs (readable only by you),
# then offers to rebuild the server so the keys take effect (they are compiled in).
#
#   ./set-keys.sh
#
# Press Enter at a prompt to keep the current value. Input is hidden.
# Where to get the keys (all free for personal use):
#   Discogs     https://www.discogs.com/settings/developers   -> create an app: Consumer Key + Consumer Secret
#   Last.fm     https://www.last.fm/api/account/create        -> API key + Shared secret
#   ListenNotes https://www.listennotes.com/api/              -> API key
#   Taddy       https://taddy.org/developers                  -> API key + User ID
set -euo pipefail
cd "$(dirname "$0")"
FILE=Constants.Secrets.cs
umask 077

current() {  # current value of a constant in the file, if any
  [ -f "$FILE" ] || return 0
  sed -n "s/.*$1 = \"\{0,1\}\([^\";]*\)\"\{0,1\};.*/\1/p" "$FILE" | head -1
}

ask() {  # ask NAME "Label" -> sets $NAME
  local name=$1 label=$2 cur val shown
  cur=$(current "$name")
  if [ -n "$cur" ] && [ "$cur" != "0" ]; then shown="set, ends in ${cur: -4}"; else shown="not set"; fi
  read -r -s -p "$label [$shown]: " val; echo
  [ -z "$val" ] && val=$cur
  if [[ "$val" == *'"'* || "$val" == *'\'* ]]; then echo "Quotes and backslashes aren't allowed." >&2; exit 1; fi
  local half=$(( ${#val} / 2 ))
  if (( ${#val} >= 16 && ${#val} % 2 == 0 )) && [ "${val:0:half}" = "${val:half}" ]; then
    echo "  That looks pasted twice; keeping the first half." >&2
    val=${val:0:half}
  fi
  printf -v "$name" '%s' "$val"
}

ask DC_API_KEY    "Discogs consumer key"
ask DC_API_SECRET "Discogs consumer secret"
ask FM_API_KEY    "Last.fm API key"
ask FM_API_SECRET "Last.fm shared secret"
ask LN_API_KEY    "ListenNotes API key"
ask TD_API_KEY    "Taddy API key"
ask TD_USER_ID    "Taddy user ID (number)"
TD_USER_ID=${TD_USER_ID:-0}
if ! [[ "$TD_USER_ID" =~ ^[0-9]+$ ]]; then echo "Taddy user ID must be a number." >&2; exit 1; fi

cat > "$FILE.new" <<EOF
namespace Zune.Net;

// Written by set-keys.sh. Run ./set-keys.sh to change, then rebuild with ./deploy.sh.
public static partial class Constants
{
    public const string DC_API_KEY = "$DC_API_KEY";
    public const string DC_API_SECRET = "$DC_API_SECRET";

    public const string LN_API_KEY = "$LN_API_KEY";

    public const string FM_API_KEY = "$FM_API_KEY";
    public const string FM_API_SECRET = "$FM_API_SECRET";

    public const string TD_API_KEY = "$TD_API_KEY";
    public const int TD_USER_ID = $TD_USER_ID;
}
EOF
mv "$FILE.new" "$FILE"
chmod 600 "$FILE"
echo "Saved $FILE (readable only by $(whoami))."
for n in DC_API_KEY DC_API_SECRET FM_API_KEY FM_API_SECRET LN_API_KEY TD_API_KEY; do
  [ -n "${!n}" ] && echo "  $n: set" || echo "  $n: empty"
done
[ "$TD_USER_ID" != "0" ] && echo "  TD_USER_ID: set" || echo "  TD_USER_ID: empty"

read -r -p "Rebuild the server now so the keys take effect? [Y/n] " yn
case "${yn:-y}" in [Nn]*) echo "Run ./deploy.sh when ready." ;; *) ./deploy.sh ;; esac
