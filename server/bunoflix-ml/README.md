# BunoFlix ML service

Optional. The app works without it (it falls back to its on-device model).

Deploy on the home server (one line; set TOKEN to a long random string, JELLYFIN_KEY to a Jellyfin API key from Dashboard > API Keys):

    cd ~ && (test -d BunoFlix || git clone --depth 1 https://github.com/Coriol1s/BunoFlix.git) && cd BunoFlix/server/bunoflix-ml && docker build -t bunoflix-ml . && docker rm -f bunoflix-ml 2>/dev/null; docker run -d --name bunoflix-ml --restart unless-stopped --network host --cpus 0.5 --memory 384m -e TOKEN=CHANGE_ME -e JELLYFIN_URL=http://localhost:8096 -e JELLYFIN_KEY=CHANGE_ME -v bunoflix-ml-data:/data bunoflix-ml

Then in BunoFlix > Settings > ML server enter `http://<tailscale-name>:8099` (the container uses host networking, so port 8099 on the server) and the same token.
Retrains every 24 hours at low priority. `POST /train` forces it, `GET /health` shows status.
