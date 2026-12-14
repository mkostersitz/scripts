#!/bin/sh
# Deploys (or updates) a private ZuneNetApi on this server.
#
#   ./deploy.sh            build and start the pinned, reviewed commit
#   ./deploy.sh <commit>   build and start a different commit of the fork (review it first!)
#   ./deploy.sh --check    prepare everything and print the merged config, but don't build or start
#
# Layout (all under ~/zune-server):
#   ZuneNetApi/                 clone of github.com/mkostersitz/ZuneNetApi at a fixed commit
#   .env                        MongoDB credentials (generated once, mode 600)
#   site.env                    this server's addresses (copy site.env.example; not in git)
#   Constants.Secrets.cs        API keys for Discogs, Last.fm, ListenNotes, Taddy (mode 600; edit, then redeploy)
#   docker-compose.override.yml, traefik.yml   private-network overrides
#   zune-cache.conf             nginx cache and rate limits in front of the services (all timings)
#   login/RstController.cs      sign-in pass-through to Microsoft (replaces the upstream controller)
#   make-certs.sh, pki/         private zune.net-only CA and the HTTPS certificate nginx serves on 443
set -eu

# Last reviewed commit of ZuneNetApi. Change only after reviewing what's new.
PINNED=ff8e36374b049d000b9b9227fe5e69e1c4f70cf4
CHECK=0
if [ "${1:-}" = "--check" ]; then CHECK=1; shift; fi
COMMIT=${1:-$PINNED}
DIR=$(cd "$(dirname "$0")" && pwd)
cd "$DIR"
umask 077

[ -f site.env ] || { echo "Missing site.env. Copy site.env.example to site.env and fill in this server's addresses." >&2; exit 1; }
. ./site.env
: "${ZUNE_TAILSCALE_IP:?set in site.env}" "${ZUNE_LAN_IP:?set in site.env}"

if [ ! -f .env ]; then
  PW=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
  cat > .env <<EOF
DOMAIN_ROOT=zune.net
MONGO_INITDB_ROOT_USERNAME=zune
MONGO_INITDB_ROOT_PASSWORD=$PW
ZuneNetContext__ConnectionString=mongodb://zune:$PW@mongodb:27017/?authSource=admin
ZuneNetContext__DatabaseName=Zune
EOF
  echo "Created .env with a random MongoDB password."
fi

if [ ! -f Constants.Secrets.cs ]; then
  cat > Constants.Secrets.cs <<'EOF'
namespace Zune.Net;

// Fill in free API keys, then run ./deploy.sh again.
// Without them the services run, but artist info (Discogs, Last.fm) and podcasts (ListenNotes, Taddy) won't load.
public static partial class Constants
{
    public const string DC_API_KEY = "";
    public const string DC_API_SECRET = "";

    public const string LN_API_KEY = "";

    public const string FM_API_KEY = "";
    public const string FM_API_SECRET = "";

    public const string TD_API_KEY = "";
    public const int TD_USER_ID = 0;
}
EOF
  echo "Created Constants.Secrets.cs with empty API keys."
fi

# The cache publishes these addresses on ports 80 and 443. If something else (e.g. Synchronet) still holds one,
# stop now rather than leave Traefik down.
[ $CHECK -eq 1 ] || for ip in "$ZUNE_TAILSCALE_IP" "$ZUNE_LAN_IP"; do
  for port in 80 443; do
    if ss -ltnH "sport = :$port" | awk '{print $4}' | grep -qx "$ip:$port" \
       && ! docker port zune-cache-1 2>/dev/null | grep -q "$ip:$port" \
       && ! docker port zune-traefik-1 2>/dev/null | grep -q "$ip:$port"; then
      echo "Port $port on $ip is in use by another program. Free it (move Synchronet to 8080/8443) and run again." >&2
      exit 1
    fi
  done
done

umask 022
[ -d ZuneNetApi/.git ] || git clone https://github.com/mkostersitz/ZuneNetApi.git ZuneNetApi
cd ZuneNetApi
git fetch --quiet origin
# --force drops the local patch below from the previous run before switching commits
git checkout --quiet --force --detach "$COMMIT"
# Fetch the two submodule libraries from your forks, not from yoshiask's account
git submodule init --quiet
for sm in "Backing/lastfm lastfm" "Backing/MetaBrainz.ListenBrainz MetaBrainz.ListenBrainz"; do
  set -- $sm
  git config "submodule.$1.url" "https://github.com/mkostersitz/$2.git"
  [ -e "$1/.git" ] && git -C "$1" remote set-url origin "https://github.com/mkostersitz/$2.git"
done
git submodule update --recursive --quiet
git submodule foreach --quiet 'echo "  $sm_path from $(git remote get-url origin) at $(git rev-parse --short HEAD)"'
echo "ZuneNetApi at $(git log -1 --format='%h %cs %s')"

# Local patch: give this server its own MusicBrainz user agent. The upstream one
# ("Zune/4.8") is shared by every ZuneNetApi install, and MusicBrainz limits traffic
# per user agent, so searches often fail with "busy" (503). The name is random and
# kept in ../musicbrainz-agent so it stays the same across deploys.
[ -s ../musicbrainz-agent ] || echo "ZuneHomeServer-$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')" > ../musicbrainz-agent
MB_AGENT=$(cat ../musicbrainz-agent)
MB_FILE=Zune.Net.Shared/Helpers/MusicBrainz.cs
sed -i "s|new(\"Zune\", \"4.8\", |new(\"$MB_AGENT\", \"1.0\", |" "$MB_FILE"
grep -q "new(\"$MB_AGENT\"" "$MB_FILE" || { echo "MusicBrainz user-agent patch did not apply; check $MB_FILE" >&2; exit 1; }
echo "MusicBrainz user agent: $MB_AGENT/1.0"

# Local patch: when MusicBrainz answers "busy" (503) or "too many requests" (429), wait
# and retry (2, 4, 8 s). If it still fails, raise an error instead of returning the reply,
# so the disk cache never stores an error for an hour. The retry handler sits between
# the cache and the network.
cat > Zune.Net.Shared/Helpers/MusicBrainzRetryHandler.cs <<'EOF'
using System;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

namespace Zune.Net.Helpers
{
    // Added by the private-server deploy.sh; not part of upstream ZuneNetApi.
    public class MusicBrainzRetryHandler : DelegatingHandler
    {
        public MusicBrainzRetryHandler() => InnerHandler = new HttpClientHandler();

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            for (var attempt = 0; ; attempt++)
            {
                var response = await base.SendAsync(request, cancellationToken);
                var busy = response.StatusCode == HttpStatusCode.ServiceUnavailable || response.StatusCode == (HttpStatusCode)429;
                if (!busy) return response;
                response.Dispose();
                if (attempt == 3)
                    throw new HttpRequestException($"MusicBrainz still busy after {attempt} retries: {request.RequestUri}");
                await Task.Delay(TimeSpan.FromSeconds(2 << attempt), cancellationToken);
            }
        }
    }
}
EOF
sed -i 's|new HttpClient(new CachedHttpClientHandler(cachePath, cacheTime));|new HttpClient(new CachedHttpClientHandler(cachePath, cacheTime) { InnerHandler = new MusicBrainzRetryHandler() });|' "$MB_FILE"
grep -q "MusicBrainzRetryHandler()" "$MB_FILE" || { echo "MusicBrainz retry patch did not apply; check $MB_FILE" >&2; exit 1; }
echo "MusicBrainz retry patch applied"

# Local patch: sign-in pass-through that logs Microsoft's error codes and creates a local member
cp ../login/RstController.cs Zune.Net.Login/Controllers/RstController.cs
echo "Sign-in controller replaced with ../login/RstController.cs"

# Local patch: serve our own sign-in settings file. On startup Zune's sign-in component downloads
# ppcrlconfig.bin over HTTP from clientconfig.passport.net (Set-ZunePrivateServer sends that name here),
# which is why editing the copy on the PC never sticks. The upstream community file already points at
# login.zunes.me; swap that for login.zune.net (same length, so the file size and signature are unchanged).
CFG=Zune.Net.Login/Resources/ppcrlconfig.bin
if [ -f ../ppcrlconfig-source.bin ]; then
  # Authentic Microsoft settings file (the format this msidcrl build expects); swap live.com -> zune.net
  cp ../ppcrlconfig-source.bin "$CFG"
  SWAP='s/live\.com/zune.net/g'
else
  # Fall back to the repo's community file (points at zunes.me)
  SWAP='s/zunes\.me/zune.net/g'
fi
before=$(wc -c < "$CFG")
sed -i "$SWAP" "$CFG"
after=$(wc -c < "$CFG")
[ "$before" = "$after" ] || { echo "ppcrlconfig.bin size changed ($before -> $after); aborting" >&2; exit 1; }
grep -qa 'login.zune.net/RST2.srf' "$CFG" || { echo "ppcrlconfig.bin patch did not apply; check $CFG" >&2; exit 1; }
grep -qa -E 'zunes.me|login.live.com/RST' "$CFG" && { echo "ppcrlconfig.bin still points at another host; aborting" >&2; exit 1; }
echo "Sign-in settings file (ppcrlconfig.bin, $after bytes) points at login.zune.net"

cp ../Constants.Secrets.cs Zune.Net.Shared/Constants.Secrets.cs
cp ../docker-compose.override.yml docker-compose.override.yml
mkdir -p local && cp ../traefik.yml local/traefik.yml && cp ../zune-cache.conf local/zune-cache.conf && cp "$CFG" local/ppcrlconfig.bin
# HTTPS certificate for nginx (created once by make-certs.sh; the CA key is never copied)
bash ../make-certs.sh
umask 077

[ -f site.env ] || { echo "Missing site.env. Copy site.env.example to site.env and fill in this server's addresses." >&2; exit 1; }
. ./site.env
: "${ZUNE_TAILSCALE_IP:?set in site.env}" "${ZUNE_LAN_IP:?set in site.env}"
mkdir -p local/pki && cp ../pki/zune-server.crt ../pki/zune-server.key ../pki/zune-root-ca.crt local/pki/
umask 022
cat ../.env ../site.env > .env

if [ $CHECK -eq 1 ]; then
  docker compose -p zune config
  exit 0
fi

docker compose -p zune build
# Port 80 moves between Traefik and the cache: if the first try races, try once more
docker compose -p zune up -d --remove-orphans || { sleep 5; docker compose -p zune up -d --remove-orphans; }
docker exec zune-cache-1 nginx -t -q && docker exec zune-cache-1 nginx -s reload
docker compose -p zune ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}'
