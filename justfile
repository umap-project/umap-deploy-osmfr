flavour := ""
set dotenv-path := "local/" + flavour

run := 'ssh "$HOST"'
with_sudo := run + ' sudo'
with_user := run + ' sudo -u umap'
with_postgres := run + ' sudo -u postgres'
with_env := run + ' ' + '''"sudo --user umap sh -c 'set -o allexport; . /srv/umap/env; set +o allexport; exec \"\$@\"' sh"'''
sudo_rsync := 'rsync --checksum --rsync-path="sudo rsync" --progress --archive'
venv := '/srv/umap/venv'
pip := with_user + ' ' + (venv / 'bin/pip')
cmd := with_env + ' ' + (venv / 'bin/umap')

version := env("VERSION", "")
umap_package := if version =~ '^@' {
    '"umap-project[deploy]@git+https://github.com/umap-project/umap' + version + '" --upgrade --force-reinstall'
} else {
    '"umap-project[deploy,sync]==' + version + '" --upgrade --no-cache-dir'
}

# On the OSM France server, https is handled by a global proxy, not in the VM.
nginx_conf := if env("HTTPS", "") == "1" { "conf/https.conf" } else { "conf/http.conf" }

# List recipes.
[default]
help:
    @{{ just_executable() }} --justfile {{ justfile() }} --list --unsorted

# Install system dependencies.
system:
    {{ with_sudo }} apt update
    {{ with_sudo }} apt install -y python3 python3-dev python3-venv wget nginx postgresql gcc postgis libpq-dev
    -{{ with_sudo }} useradd -m -d /srv/umap -s /bin/bash -b /srv/ umap --system -c \"uMap System User\"
    {{ with_sudo }} mkdir --parents /etc/umap
    {{ with_sudo }} chown umap:users /etc/umap/

# Create the database.
db:
    -{{ with_postgres }} createuser umap
    -{{ with_postgres }} createdb umap -O umap
    {{ with_postgres }} psql umap -c \"CREATE EXTENSION IF NOT EXISTS postgis\"
    {{ with_postgres }} psql umap -c \"CREATE EXTENSION IF NOT EXISTS unaccent\"

# Create python virtualenv.
venv:
    {{ with_user }} python3 -m venv {{ venv }}
    {{ pip }} install pip wheel -U

# Deploy custom settings.
settings:
    {{ sudo_rsync }} "settings/{{ flavour }}.py" "$HOST":/etc/umap/umap.conf

# Deploy env file (secrets) in /srv/umap/env.
env:
    {{ sudo_rsync }} "env/{{ flavour }}" "$HOST":/srv/umap/env

# Deploy custom templates.
templates:
    if [ -n "${CUSTOM_TEMPLATES:-}" ]; then \
        {{ with_user }} mkdir --parents /srv/umap/theme; \
        rsync --checksum --rsync-path="sudo --user umap rsync" --progress --archive "$CUSTOM_TEMPLATES" "$HOST":/srv/umap/theme/templates/; \
    fi

# Deploy uMap customization files (settings, templates).
customize: settings templates

# Configure Nginx.
http:
    {{ sudo_rsync }} conf/umap-nginx.conf "$HOST":/etc/nginx/snippets/umap.conf
    envsubst '${DOMAIN}' < {{ nginx_conf }} | {{ with_sudo }} tee /etc/nginx/sites-enabled/umap > /dev/null
    {{ with_sudo }} systemctl restart nginx

# Restart nginx and umap.
restart:
    {{ with_sudo }} systemctl restart umap nginx

# Bootstrap server.
bootstrap: system db venv customize update http restart

# Update umap python package and deps.
update:
    {{ pip }} install {{ umap_package }}
    @if [ -n "${CUSTOM_PACKAGES:-}" ]; then {{ pip }} install $CUSTOM_PACKAGES; fi
    {{ cmd }} collectstatic --noinput --verbosity 0
    {{ cmd }} migrate

# Update and restart.
deploy: update restart

# Install and enable the systemd service.
service:
    {{ sudo_rsync }} conf/umap.service "$HOST":/etc/systemd/system/umap.service
    {{ with_sudo }} systemctl enable umap.service

# Install the daily cron script.
cron:
    {{ sudo_rsync }} conf/daily.sh "$HOST":/etc/cron.daily/umap

# Follow umap logs.
logs:
    {{ with_sudo }} journalctl --unit umap --follow --lines 100
