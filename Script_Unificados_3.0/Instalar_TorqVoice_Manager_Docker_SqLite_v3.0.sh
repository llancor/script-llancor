#!/usr/bin/env bash
# ===========================================================================
# TORQVOICE MANAGER v3.0 - Debian 12 y Debian 13 (64 bits, amd64)
# ---------------------------------------------------------------------------
# Al instalar pregunta dos cosas:
#   1) Tipo de instalación:  Docker   o   normal (directo en Debian, sin Docker)
#   2) Base de datos:        SQLite   o   PostgreSQL
#
# No compila nada: usa la versión oficial ya compilada de Torqvoice
# (ghcr.io/torqvoice/torqvoice). Con SQLite se le cambia el punto donde abre la
# base de datos y NO se instala PostgreSQL.
#
#   /opt/torqvoice           programa, configuración (.env) y, salvo en
#                            Docker + PostgreSQL, los datos (carpeta datos/)
#   /var/backups/torqvoice   respaldos
#
# Reconoce lo instalado con el Manager v2.1 (Docker + PostgreSQL) y lo respeta.
#
# Uso:  sudo bash Instalar_TorqVoice_Manager_v3.0.sh
#
# Torqvoice es de sus autores (Elastic License 2.0). La opción SQLite es una
# modificación local, no oficial. La licencia no permite ofrecerlo a terceros
# como servicio alojado.
# ===========================================================================
set -uo pipefail

RED=$'\e[0;31m'; GREEN=$'\e[0;32m'; YELLOW=$'\e[1;33m'; CYAN=$'\e[0;36m'; WHITE=$'\e[1;37m'; NC=$'\e[0m'
TORQ_DIR="/opt/torqvoice"
RESPALDOS="/var/backups/torqvoice"
CONF="$TORQ_DIR/instalacion.conf"
ENV_FILE="$TORQ_DIR/.env"
SERVICIO="torqvoice"
UNIDAD="/etc/systemd/system/$SERVICIO.service"
USUARIO="torqvoice"
UID_DOCKER=1001     # usuario «nextjs» de la imagen oficial
REPO="torqvoice/torqvoice"
IMAGEN="ghcr.io/$REPO"
# Última versión probada con SQLite: se usa si una más nueva no se deja adaptar.
VERSION_PROBADA="v1.2.85"
TIPO=""; BASE=""; URL=""; PUERTO_NUEVO=3000
TOKEN=""; MANIFIESTO=""; FICHA=""

info(){  printf '%s\n' "${CYAN}==>${NC} $*" >&2; }
ok(){    printf '%s\n' "${GREEN}✅ $*${NC}" >&2; }
aviso(){ printf '%s\n' "${YELLOW}⚠️  $*${NC}" >&2; }
fail(){  printf '%s\n' "${RED}❌ $*${NC}" >&2; }
pausa(){ echo; read -rp "ENTER para continuar..." _ || exit 0; }
confirmar(){ local r; read -rp "$1 [s/N]: " r || return 1; [[ "$r" =~ ^[sS]$ ]]; }

if [[ $EUID -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then exec sudo bash "$0" "$@"; fi
  fail 'Ejecuta este script como root:  su -c "bash Instalar_TorqVoice_Manager_v3.0.sh"'
  exit 1
fi
CARPETA_INICIAL="$PWD"
cd / || exit 1

# --- Estado y configuración --------------------------------------------------
leer_clave(){ sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -n1; }
poner_clave(){   # poner_clave ARCHIVO CLAVE VALOR
  local tmp="$1.tmp"
  ( umask 077; { grep -v "^$2=" "$1" 2>/dev/null; printf '%s=%s\n' "$2" "$3"; } > "$tmp" ) && mv -f "$tmp" "$1"
}
cargar_estado(){
  TIPO=""; BASE=""
  if [[ -f "$CONF" ]]; then
    TIPO="$(leer_clave "$CONF" TIPO)"; BASE="$(leer_clave "$CONF" BASE)"
  elif [[ -f "$TORQ_DIR/docker-compose.yml" && -f "$ENV_FILE" ]]; then
    TIPO=docker; BASE=postgres     # instalado con el Manager v2.1
  fi
}
guardar_conf(){ printf 'TIPO=%s\nBASE=%s\nVERSION=%s\n' "$TIPO" "$BASE" "$1" > "$CONF"; }
instalado(){ [[ -n "$TIPO" ]]; }
exigir_instalado(){ instalado || { fail "TorqVoice no está instalado"; return 1; }; }
puerto(){ local p; p="$(leer_clave "$ENV_FILE" PORT)"; printf '%s' "${p:-3000}"; }
version_instalada(){
  local v; v="$(leer_clave "$CONF" VERSION)"
  if [[ -z "$v" && "$TIPO" == docker ]]; then
    v="$(docker inspect torqvoice --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null | sed -n 's/^APP_VERSION=//p')"
  fi
  printf '%s' "${v:-desconocida}"
}
nombre_tipo(){ if [[ "$TIPO" == docker ]]; then printf 'Docker'; else printf 'Normal (sin Docker)'; fi; }
nombre_base(){ if [[ "$BASE" == sqlite ]]; then printf 'SQLite'; else printf 'PostgreSQL'; fi; }
dc(){ ( cd "$TORQ_DIR" && docker compose "$@" ); }

header(){
  clear 2>/dev/null || true
  cargar_estado
  printf '%s\n' "${CYAN}═══════════════════════════════════════════════════════"
  printf '%s\n' "                 TORQVOICE MANAGER v3.0"
  printf '%s\n' "═══════════════════════════════════════════════════════${NC}"
  if instalado; then printf 'Instalado: %s + %s · %s\n\n' "$(nombre_tipo)" "$(nombre_base)" "$(version_instalada)"
  else printf 'TorqVoice no está instalado en este equipo\n\n'; fi
}

# --- Requisitos ----------------------------------------------------------------
dato_sistema(){ sed -n "s/^$1=//p" /etc/os-release | tr -d '"'; }
revisar_sistema(){
  local id ver
  id="$(dato_sistema ID)"; ver="$(dato_sistema VERSION_ID)"
  if [[ "$id" != debian || ! "$ver" =~ ^1[23]$ ]]; then
    aviso "Este script es para Debian 12 o 13, y este equipo tiene: $id $ver"
    confirmar "¿Continuar de todos modos?" || return 1
  fi
  [[ "$(dpkg --print-architecture)" == amd64 ]] || { fail "TorqVoice solo se publica para equipos de 64 bits Intel/AMD (amd64)."; return 1; }
}
espacio_libre(){   # espacio_libre GB
  local libre; libre="$(df -Pk /opt | awk 'NR==2 {print int($4/1048576)}')"
  (( libre >= $1 )) || { fail "Se necesitan $1 GB libres en el disco y hay $libre GB."; return 1; }
}
apt_lista(){ apt-get update </dev/null || aviso "apt-get update dio errores; se intenta seguir."; }
apt_instalar(){ DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" </dev/null; }

dependencias_base(){
  local c falta=0
  for c in curl jq openssl ss tar gzip; do command -v "$c" >/dev/null 2>&1 || falta=1; done
  (( falta )) || return 0
  info "Instalando herramientas básicas..."
  apt_lista
  apt_instalar ca-certificates curl jq openssl iproute2 tar gzip || { fail "No se pudieron instalar las herramientas básicas."; return 1; }
}

docker_listo(){ command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; }
dependencias_docker(){
  dependencias_base || return 1
  if ! docker_listo; then
    info "Configurando el repositorio oficial de Docker..."
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL --retry 4 https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc || { fail "No se pudo descargar la clave de Docker."; return 1; }
    chmod a+r /etc/apt/keyrings/docker.asc
    # Se reemplaza la configuración anterior de Docker: dos entradas distintas bloquean apt.
    rm -f /etc/apt/sources.list.d/docker.list /etc/apt/sources.list.d/docker.sources
    printf 'deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian %s stable\n' \
      "$(dato_sistema VERSION_CODENAME)" > /etc/apt/sources.list.d/docker.list
    apt_lista
    if command -v docker >/dev/null 2>&1; then
      info "Docker ya está; falta Docker Compose..."
      apt_instalar docker-compose-plugin || apt_instalar docker-compose || true
    else
      info "Instalando Docker..."
      apt_instalar docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin || { fail "Error instalando Docker"; return 1; }
    fi
  fi
  systemctl enable --now docker >/dev/null 2>&1
  docker_listo || { fail "No quedó disponible Docker Compose."; return 1; }
  docker info >/dev/null 2>&1 || { fail "Docker está instalado pero no responde (revisa: systemctl status docker)."; return 1; }
  ok "$(docker --version)"
}

dependencias_normal(){
  dependencias_base || return 1
  if ! command -v ffmpeg >/dev/null 2>&1; then
    info "Instalando ffmpeg (para los videos)..."
    apt_lista
    apt_instalar --no-install-recommends ffmpeg || aviso "Sin ffmpeg TorqVoice funciona, pero no reduce los videos."
  fi
  if [[ "$BASE" == postgres ]]; then
    if ! command -v pg_lsclusters >/dev/null 2>&1 || ! command -v pg_dump >/dev/null 2>&1; then
      info "Instalando PostgreSQL..."
      apt_lista
      apt_instalar postgresql || { fail "No se pudo instalar PostgreSQL."; return 1; }
    fi
    systemctl enable --now postgresql >/dev/null 2>&1
    esperar_postgres || return 1
  fi
}

verificar_dependencias(){
  revisar_sistema || return 1
  if ! instalado; then preguntar_tipo && preguntar_base || return 1; fi
  if [[ "$TIPO" == docker ]]; then dependencias_docker || return 1; else dependencias_normal || return 1; fi
  ok "SISTEMA LISTO ($(nombre_tipo) + $(nombre_base))"
}

# --- Preguntas -------------------------------------------------------------------
preguntar_tipo(){
  local r
  echo
  printf '%s\n' "${WHITE}¿Cómo quieres instalar TorqVoice?${NC}"
  echo "1) Con Docker"
  echo "2) Instalación normal (directo en Debian, sin Docker)"
  while true; do
    read -rp "Opción: " r || return 1
    case "$r" in 1) TIPO=docker; return 0 ;; 2) TIPO=normal; return 0 ;; *) echo "Escribe 1 o 2." ;; esac
  done
}
preguntar_base(){
  local r
  echo
  printf '%s\n' "${WHITE}¿Qué base de datos quieres usar?${NC}"
  echo "1) SQLite      (liviana, para pocas cuentas; no instala PostgreSQL)"
  echo "2) PostgreSQL  (la oficial de TorqVoice; usa más memoria)"
  while true; do
    read -rp "Opción: " r || return 1
    case "$r" in 1) BASE=sqlite; return 0 ;; 2) BASE=postgres; return 0 ;; *) echo "Escribe 1 o 2." ;; esac
  done
}
preguntar_puerto(){
  local r
  echo
  while true; do
    read -rp "Puerto de TorqVoice [3000]: " r || return 1
    r="${r:-3000}"
    if [[ ! "$r" =~ ^[1-9][0-9]{3,4}$ ]] || (( r < 1024 || r > 65535 )); then echo "Usa un número entre 1024 y 65535."; continue; fi
    if ss -ltnH "sport = :$r" | grep -q .; then echo "El puerto $r ya lo usa otro programa."; continue; fi
    PUERTO_NUEVO="$r"; return 0
  done
}
configurar_url(){   # configurar_url PUERTO  -> deja la dirección en URL
  local p="$1" ip op dato proto
  ip="$(hostname -I | awk '{print $1}')"
  echo
  echo "════════════════════════════════════"
  echo "      CONFIGURACIÓN DE URL"
  echo "════════════════════════════════════"
  echo "Es la dirección que se escribirá en el navegador. TorqVoice solo"
  echo "deja iniciar sesión desde esa dirección exacta."
  echo
  echo "1) Usar IP detectada ($ip)"
  echo "2) Ingresar IP manual"
  echo "3) Ingresar DNS / Dominio"
  echo
  read -rp "Opción [1]: " op || return 1
  case "$op" in
    2) read -rp "Ingrese IP: " dato || return 1; URL="http://$dato:$p" ;;
    3)
      read -rp "Ingrese dominio (ej: taller.midominio.cl): " dato || return 1
      dato="${dato#http://}"; dato="${dato#https://}"; dato="${dato%%/*}"
      echo "1) HTTP"; echo "2) HTTPS"
      read -rp "Protocolo: " proto || return 1
      if [[ "$proto" == 2 ]]; then URL="https://$dato"; else URL="http://$dato"; fi ;;
    *) URL="http://$ip:$p" ;;
  esac
  if [[ ! "$URL" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then fail "Dirección no válida: $URL"; return 1; fi
  echo; echo "URL configurada: $URL"
}

# --- Descargar la versión oficial (sin Docker) --------------------------------------
# La imagen oficial son archivos .tar.gz identificados por su suma SHA-256.
renovar_token(){
  TOKEN="$(curl -fsSL --retry 4 --connect-timeout 60 "https://ghcr.io/token?scope=repository:$REPO:pull" | jq -r .token)"
}
registro(){   # registro RUTA [opciones de curl]
  local ruta="$1"; shift
  curl -fsSL --retry 4 --connect-timeout 60 -H "Authorization: Bearer $TOKEN" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "$@" "https://ghcr.io/v2/$REPO/$ruta"
}
leer_version(){   # leer_version ETIQUETA -> MANIFIESTO y FICHA (configuración de la imagen)
  local d
  renovar_token || return 1
  MANIFIESTO="$(registro "manifests/$1")" || return 1
  if jq -e '.manifests' >/dev/null 2>&1 <<< "$MANIFIESTO"; then
    d="$(jq -r '[.manifests[] | select(.platform.os=="linux" and .platform.architecture=="amd64")][0].digest' <<< "$MANIFIESTO")"
    MANIFIESTO="$(registro "manifests/$d")" || return 1
  fi
  FICHA="$(registro "blobs/$(jq -r .config.digest <<< "$MANIFIESTO")")" || return 1
}
dato_ficha(){ jq -r --arg k "$1=" '.config.Env[] | select(startswith($k)) | ltrimstr($k)' <<< "$FICHA"; }
ultima_version(){
  local v
  leer_version latest || { fail "No se pudo consultar la última versión (¿hay internet?)."; return 1; }
  v="$(dato_ficha APP_VERSION)"
  [[ "$v" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { fail "Versión no reconocida: $v"; return 1; }
  printf '%s' "$v"
}

descargar_node(){   # descargar_node 22.x.y
  local v="$1" dir="$TORQ_DIR/node/v$1" nombre="node-v$1-linux-x64" tmp="$TORQ_DIR/.trabajo"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { fail "Versión de Node no reconocida: $v"; return 1; }
  [[ -x "$dir/bin/node" ]] && return 0
  info "Descargando Node $v (nodejs.org)..."
  mkdir -p "$tmp" "$TORQ_DIR/node"
  if ! { curl -fsSL --retry 4 -o "$tmp/$nombre.tar.gz" "https://nodejs.org/dist/v$v/$nombre.tar.gz" \
         && curl -fsSL --retry 4 "https://nodejs.org/dist/v$v/SHASUMS256.txt" | grep " $nombre.tar.gz\$" > "$tmp/node.sha256" \
         && ( cd "$tmp" && sha256sum -c --quiet node.sha256 ); }; then
    fail "No se pudo descargar Node, o llegó dañado."; return 1
  fi
  rm -rf "${tmp:?}/$nombre" "$dir"
  tar -xzf "$tmp/$nombre.tar.gz" -C "$tmp" --no-same-owner && mv "$tmp/$nombre" "$dir" && rm -f "$tmp/$nombre.tar.gz"
}
node_de(){ printf '%s/node/v%s/bin/node' "$TORQ_DIR" "$(cat "$TORQ_DIR/versiones/$1/NODE")"; }

bajar_capas(){   # bajar_capas VERSION CARPETA
  local v="$1" tmp="$2" desde capas=() c i=0 b
  # Las primeras capas son el sistema Alpine; el programa empieza en «WORKDIR /app».
  desde="$(jq '[.history[] | select(.empty_layer != true) | .created_by | test("WORKDIR /app")] | index(true) // 0' <<< "$FICHA")"
  mapfile -t capas < <(jq -r --argjson n "$desde" '.layers[$n:][].digest' <<< "$MANIFIESTO")
  (( ${#capas[@]} )) || { fail "La versión $v no trae archivos."; return 1; }
  for c in "${capas[@]}"; do
    i=$((i + 1)); info "Descargando TorqVoice $v ($i de ${#capas[@]})..."
    renovar_token && registro "blobs/$c" -o "$tmp.tgz" || { fail "Se cortó la descarga. Vuelve a intentarlo."; return 1; }
    printf '%s  %s\n' "${c#sha256:}" "$tmp.tgz" | sha256sum -c --quiet || { fail "Un archivo llegó dañado. Vuelve a intentarlo."; return 1; }
    # Marcas «.wh.»: archivos que esta capa elimina de las anteriores.
    while IFS= read -r b; do
      if [[ "/$b/" == */../* ]]; then continue
      elif [[ "$b" == */.wh..wh..opq ]]; then find "$tmp/${b%/*}" -mindepth 1 -delete 2>/dev/null
      else rm -rf "${tmp:?}/${b%/*}/${b##*/.wh.}"; fi
    done < <(tar -tzf "$tmp.tgz" | grep '/\.wh\.')
    tar -xzf "$tmp.tgz" -C "$tmp" --no-same-owner --exclude='.wh.*' || { fail "No se pudo descomprimir."; return 1; }
    rm -f "$tmp.tgz"
  done
}
descargar_app(){   # descargar_app VERSION -> $TORQ_DIR/versiones/VERSION   (2 = no se dejó adaptar)
  local v="$1" destino="$TORQ_DIR/versiones/$1" tmp="$TORQ_DIR/.trabajo/imagen" node
  leer_version "$v" || { fail "No se pudo consultar TorqVoice $v (¿hay internet?)."; return 1; }
  descargar_node "$(dato_ficha NODE_VERSION)" || return 1
  if [[ ! -f "$destino/.completa" ]]; then
    rm -rf "$tmp" "$destino"; mkdir -p "$tmp" "$destino"
    bajar_capas "$v" "$tmp" || return 1
    [[ -f "$tmp/app/server.js" && -d "$tmp/app/tools" ]] || { fail "La versión $v no tiene la forma esperada."; return 1; }
    rm -rf "$tmp/app/data"
    mv "$tmp/app" "$destino/app" || return 1
    [[ -f "$tmp/usr/local/bin/restic" ]] && mv "$tmp/usr/local/bin/restic" "$destino/restic"
    dato_ficha NODE_VERSION > "$destino/NODE"
    rm -rf "$tmp"
    touch "$destino/.completa"
  fi
  node="$(node_de "$v")"
  if [[ "$BASE" == sqlite ]]; then
    escribir_sqlite "$destino/app/tools/sqlite" || return 1
    info "Adaptando a SQLite (no compila nada; puede tardar un par de minutos)..."
    "$node" --disable-warning=ExperimentalWarning "$destino/app/tools/sqlite/aplicar.mjs" "$destino/app" >&2 || return 2
  else
    # Prisma baja aquí su herramienta de migraciones para Debian. No toca la base.
    info "Preparando las migraciones de PostgreSQL..."
    ( cd "$destino/app/tools" && DATABASE_URL='postgresql://sin-uso:sin-uso@127.0.0.1:1/sin-uso' CHECKPOINT_DISABLE=1 \
        "$node" node_modules/prisma/build/index.js migrate diff --from-empty --to-schema prisma/schema --script >/dev/null ) \
      || { fail "No se pudo preparar la herramienta de migraciones (¿hay internet?)."; return 1; }
  fi
  chown -R "$USUARIO:$USUARIO" "$destino/app" && chmod -R a+rX "$TORQ_DIR/node" "$destino"
}

# --- Instalación normal ----------------------------------------------------------------
preparar_usuario(){
  id "$USUARIO" >/dev/null 2>&1 || useradd --system --user-group --home-dir "$TORQ_DIR" --no-create-home --shell /usr/sbin/nologin "$USUARIO" || return 1
  mkdir -p "$TORQ_DIR/datos/uploads" && chown -R "$USUARIO:$USUARIO" "$TORQ_DIR/datos" && chmod 750 "$TORQ_DIR/datos"
}
escribir_unidad(){   # escribir_unidad VERSION
  local v="$1" node app datos="$TORQ_DIR/datos" pg='' extra previo arranque
  node="$(node_de "$v")"; app="$TORQ_DIR/versiones/$v/app"
  if [[ "$BASE" == sqlite ]]; then
    extra="Environment=DATABASE_URL=file:$datos/torqvoice.db REALTIME_BRIDGE=off"
    previo="$node tools/sqlite/base.mjs preparar --app $app --db $datos/torqvoice.db"
    arranque="$node --import ./tools/sqlite/cargar.mjs server.js"
  else
    pg=' postgresql.service'; extra='Environment=CHECKPOINT_DISABLE=1'
    previo="/bin/sh -c 'cd $app/tools && exec $node node_modules/prisma/build/index.js migrate deploy'"
    arranque="$node server.js"
  fi
  cat > "$UNIDAD" <<EOF
[Unit]
Description=TorqVoice $v ($(nombre_base))
After=network-online.target$pg
Wants=network-online.target$pg

[Service]
Type=simple
User=$USUARIO
Group=$USUARIO
WorkingDirectory=$app
EnvironmentFile=$ENV_FILE
Environment=NODE_ENV=production HOSTNAME=0.0.0.0 NEXT_TELEMETRY_DISABLED=1 APP_VERSION=$v
Environment=NODE_OPTIONS=--disable-warning=ExperimentalWarning
Environment=DATA_ROOT=$datos RESTIC_BIN=$TORQ_DIR/versiones/$v/restic HOME=$datos
$extra
ExecStartPre=$previo
ExecStart=$arranque
TimeoutStartSec=300
Restart=on-failure
RestartSec=5
UMask=0027
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload && systemctl enable "$SERVICIO" >/dev/null 2>&1
}
crear_base_postgres(){
  local clave; clave="$(openssl rand -hex 24)"
  if [[ -n "$(runuser -u postgres -- psql -Atqc "select 1 from pg_database where datname='torqvoice'")" ]]; then
    fail "Ya existe una base PostgreSQL llamada «torqvoice» en este equipo. No se tocó."; return 1
  fi
  runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q <<EOF || return 1
DO \$\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='torqvoice') THEN CREATE ROLE torqvoice LOGIN; END IF; END \$\$;
ALTER ROLE torqvoice LOGIN PASSWORD '$clave';
CREATE DATABASE torqvoice OWNER torqvoice ENCODING 'UTF8' TEMPLATE template0;
EOF
  poner_clave "$ENV_FILE" DATABASE_URL "postgresql://torqvoice:$clave@127.0.0.1:$(runuser -u postgres -- psql -Atqc 'show port')/torqvoice"
}

# --- Docker ----------------------------------------------------------------------------
escribir_docker_sqlite(){
  escribir_sqlite "$TORQ_DIR/sqlite" || return 1
  cat > "$TORQ_DIR/Dockerfile" <<'EOF'
# Versión oficial de Torqvoice, adaptada a SQLite. No compila la aplicación.
ARG TORQ_VERSION
FROM ghcr.io/torqvoice/torqvoice:${TORQ_VERSION}
USER root
COPY sqlite/ ./tools/sqlite/
RUN chmod -R a+rX tools/sqlite && node --disable-warning=ExperimentalWarning tools/sqlite/aplicar.mjs /app
USER nextjs
ENTRYPOINT ["sh", "tools/sqlite/entrada.sh"]
CMD ["node", "--disable-warning=ExperimentalWarning", "--import", "./tools/sqlite/cargar.mjs", "server.js"]
EOF
  printf '%s\n' '*' '!sqlite' > "$TORQ_DIR/.dockerignore"
  cat > "$TORQ_DIR/docker-compose.yml" <<'EOF'
# Torqvoice con SQLite: un solo contenedor, sin PostgreSQL.
# Los datos quedan en ./datos (la base es datos/torqvoice.db).
services:
  app:
    container_name: torqvoice
    build:
      context: .
      args:
        TORQ_VERSION: ${TORQ_VERSION}
    image: torqvoice-sqlite:${TORQ_VERSION}
    restart: unless-stopped
    ports:
      - "${PORT:-3000}:3000"
    env_file: .env
    environment:
      PORT: "3000"
      DATABASE_URL: file:/app/data/torqvoice.db
      DATA_ROOT: /app/data
      REALTIME_BRIDGE: "off"
    volumes:
      - ./datos:/app/data
EOF
  mkdir -p "$TORQ_DIR/datos/uploads" "$TORQ_DIR/datos/backups"
  chown -R "$UID_DOCKER:$UID_DOCKER" "$TORQ_DIR/datos" && chmod 750 "$TORQ_DIR/datos"
}
bajar_compose_oficial(){
  local nuevo="$TORQ_DIR/docker-compose.yml.nuevo"
  if curl -fsSL --retry 4 -o "$nuevo" https://raw.githubusercontent.com/Torqvoice/torqvoice/main/docker-compose.yml && grep -q "$IMAGEN" "$nuevo"; then
    mv -f "$nuevo" "$TORQ_DIR/docker-compose.yml"
  else rm -f "$nuevo"; fail "No se pudo descargar el docker-compose.yml oficial."; return 1; fi
}
escribir_ajuste_postgres(){
  cat > "$TORQ_DIR/docker-compose.override.yml" <<'EOF'
# Ajustes sobre el docker-compose.yml oficial: el puerto elegido, y PostgreSQL
# accesible solo desde TorqVoice.
services:
  app:
    ports: !override
      - "${PORT:-3000}:3000"
  db:
    ports: !reset []
EOF
}

# --- Arranque y comprobación -------------------------------------------------------------
esperar_postgres(){
  local i
  for ((i = 0; i < 60; i++)); do
    if [[ "$TIPO" == docker ]]; then docker exec torqvoice-db pg_isready -U torqvoice >/dev/null 2>&1 && return 0
    else runuser -u postgres -- psql -Atqc 'select 1' >/dev/null 2>&1 && return 0; fi
    sleep 1
  done
  fail "PostgreSQL no responde."; return 1
}
responde(){ curl -fs -o /dev/null --max-time 8 "http://127.0.0.1:$(puerto)/api/v1/health"; }
esperar_torqvoice(){
  local fin=$((SECONDS + 240))
  info "Esperando que TorqVoice responda (hasta 4 minutos)..."
  while (( SECONDS < fin )); do
    responde && { ok "TorqVoice está funcionando"; return 0; }
    if [[ "$TIPO" == normal ]] && systemctl is-failed --quiet "$SERVICIO"; then break; fi
    sleep 2
  done
  fail "TorqVoice no respondió. Últimas líneas del registro:"
  if [[ "$TIPO" == docker ]]; then dc logs --tail 30 app >&2; else journalctl -u "$SERVICIO" -n 30 --no-pager >&2; fi
  return 1
}
arrancar(){   # aplica la configuración actual y comprueba
  if [[ "$TIPO" == docker ]]; then
    dc up -d --force-recreate --no-build app || { fail "Docker no pudo iniciar TorqVoice."; return 1; }
  else
    systemctl reset-failed "$SERVICIO" 2>/dev/null
    systemctl restart "$SERVICIO" || true
  fi
  esperar_torqvoice
}
detener(){ if [[ "$TIPO" == docker ]]; then dc stop app >/dev/null 2>&1; else systemctl stop "$SERVICIO"; fi; }

# --- Instalar ------------------------------------------------------------------------------
crear_env(){
  ( umask 077; : > "$ENV_FILE" )
  poner_clave "$ENV_FILE" BETTER_AUTH_SECRET "$(openssl rand -hex 32)"
  poner_clave "$ENV_FILE" INTEGRATIONS_ENCRYPTION_KEY "$(openssl rand -hex 32)"
  poner_clave "$ENV_FILE" NEXT_PUBLIC_APP_URL "$URL"
  poner_clave "$ENV_FILE" PORT "$PUERTO_NUEVO"
}
preparar_version(){   # deja lista esa versión sin tocar la que está funcionando
  local v="$1"
  if [[ "$TIPO" == normal ]]; then descargar_app "$v"; return; fi
  if [[ "$BASE" == postgres ]]; then dc pull; return; fi
  escribir_docker_sqlite || return 1
  ( cd "$TORQ_DIR" && TORQ_VERSION="$v" docker compose build --pull ) || return 2
}
activar_version(){
  local v="$1"
  poner_clave "$ENV_FILE" TORQ_VERSION "$v"
  guardar_conf "$v"
  if [[ "$TIPO" == normal ]]; then escribir_unidad "$v" || return 1
  elif [[ "$BASE" == postgres ]]; then dc up -d db && esperar_postgres || return 1; fi
  arrancar
}
instalar_pasos(){
  local v="$1" r=0
  if [[ "$TIPO" == normal ]]; then
    preparar_usuario || return 1
    if [[ "$BASE" == postgres ]]; then crear_base_postgres || return 1; fi
  elif [[ "$BASE" == postgres ]]; then
    poner_clave "$ENV_FILE" POSTGRES_PASSWORD "$(openssl rand -hex 24)"
    bajar_compose_oficial && escribir_ajuste_postgres || return 1
  fi
  preparar_version "$v" || r=$?
  if (( r == 2 )) && [[ "$v" != "$VERSION_PROBADA" ]]; then
    aviso "La versión $v no se pudo adaptar a SQLite. Se usará $VERSION_PROBADA, la última probada."
    v="$VERSION_PROBADA"; r=0
    preparar_version "$v" || r=$?
  fi
  (( r == 0 )) || return 1
  activar_version "$v"
}
instalar_torqvoice(){
  local v
  if instalado; then
    aviso "TorqVoice ya está instalado ($(nombre_tipo) + $(nombre_base))."
    echo "Usa Actualizar (7). Para cambiar de tipo o de base de datos hay que"
    echo "desinstalar (8) e instalar de nuevo: los datos no pasan solos de una base a otra."
    return 1
  fi
  if [[ -n "$(ls -A "$TORQ_DIR" 2>/dev/null)" ]]; then
    fail "La carpeta $TORQ_DIR ya tiene archivos y no es una instalación reconocida. Muévela y vuelve a intentarlo."; return 1
  fi
  revisar_sistema && espacio_libre 4 || return 1
  preguntar_tipo && preguntar_base || return 1
  if [[ "$TIPO" == docker ]]; then dependencias_docker || return 1; else dependencias_normal || return 1; fi
  preguntar_puerto && configurar_url "$PUERTO_NUEVO" || return 1
  echo
  printf '%s\n' "${WHITE}Se instalará: $(nombre_tipo) + $(nombre_base), en $URL${NC}"
  confirmar "¿Continuar?" || { echo "Cancelado."; return 1; }

  v="$(ultima_version)" || return 1
  mkdir -p "$TORQ_DIR" "$RESPALDOS" && chmod 755 "$TORQ_DIR" && chmod 700 "$RESPALDOS" || return 1
  crear_env
  guardar_conf "$v"
  if ! instalar_pasos "$v"; then
    fail "La instalación no terminó (el motivo está arriba)."
    if confirmar "¿Quitar lo que quedó a medias, para poder intentarlo de nuevo?"; then eliminar_todo; echo "Listo: puedes volver a intentarlo."; fi
    return 1
  fi
  echo
  ok "Instalación completada: $(nombre_tipo) + $(nombre_base), $(version_instalada)"
  mostrar_url
  echo "La primera cuenta que se crea es la del dueño: créala ahora mismo."
}

# --- Actualizar ---------------------------------------------------------------------------------
actualizar_torqvoice(){
  local v actual respaldo r=0 anterior=''
  exigir_instalado && espacio_libre 3 && dependencias_base || return 1
  v="$(ultima_version)" || return 1
  actual="$(version_instalada)"
  if [[ "$v" == "$actual" ]]; then ok "Ya tienes la última versión ($v)."; return 0; fi
  echo "Versión instalada: $actual"; echo "Versión nueva:     $v"
  confirmar "¿Actualizar? (antes se guarda un respaldo de la base)" || return 1

  if [[ "$TIPO" == docker && "$BASE" == postgres ]]; then anterior="$(docker inspect torqvoice --format '{{.Image}}' 2>/dev/null)"; fi
  info "Respaldando la base de datos..."
  respaldo="$(crear_respaldo antes-de-actualizar)" || { fail "No se pudo respaldar. No se cambió nada."; return 1; }
  ok "Respaldo: $respaldo"
  preparar_version "$v" || r=$?
  if (( r )); then
    fail "No se pudo preparar la versión $v: sigues con $actual y tus datos no cambiaron."; return 1
  fi
  if activar_version "$v"; then ok "Actualizado a $v"; limpiar_versiones "$v" "$actual"; return 0; fi
  volver_atras "$actual" "$respaldo" "$anterior"
  return 1
}
volver_atras(){   # volver_atras VERSION RESPALDO IMAGEN_ANTERIOR
  aviso "La versión nueva no funcionó. Volviendo a $1 con los datos de antes..."
  detener
  if [[ -n "$3" ]]; then docker tag "$3" "$IMAGEN:latest"; fi
  if reponer_respaldo "$2" solo-base && activar_version "$1"; then ok "Se volvió a $1 y está funcionando."
  else fail "No se pudo volver solo. Tu base de datos está a salvo en: $2"; fi
}
imagenes_sqlite(){ docker image ls --format '{{.Repository}}:{{.Tag}}' | grep -E "^(torqvoice-sqlite|$IMAGEN):v"; }
limpiar_versiones(){   # conserva la versión actual y la anterior
  local d v
  if [[ "$TIPO" == normal ]]; then
    for d in "$TORQ_DIR"/versiones/v*; do
      v="${d##*/}"
      if [[ -d "$d" && "$v" != "$1" && "$v" != "$2" ]]; then rm -rf "$d"; fi
    done
  elif [[ "$BASE" == sqlite ]]; then
    while IFS= read -r d; do
      v="${d##*:}"
      if [[ "$v" != "$1" && "$v" != "$2" ]]; then docker image rm "$d" >/dev/null 2>&1; fi
    done < <(imagenes_sqlite)
  fi
}

# --- Respaldos ---------------------------------------------------------------------------------
carpeta_uploads(){
  if [[ "$TIPO" == docker && "$BASE" == postgres ]]; then
    docker inspect torqvoice --format '{{range .Mounts}}{{if eq .Destination "/app/data/uploads"}}{{.Source}}{{end}}{{end}}' 2>/dev/null
  else printf '%s/datos/uploads' "$TORQ_DIR"; fi
}
copiar_base(){   # copiar_base CARPETA  (se puede hacer con TorqVoice en uso)
  local v copia="$TORQ_DIR/datos/.respaldo.db"
  v="$(version_instalada)"
  if [[ "$BASE" == sqlite ]]; then
    rm -f "$copia"
    if [[ "$TIPO" == docker ]]; then
      dc run --rm --no-deps -T --entrypoint node app --disable-warning=ExperimentalWarning tools/sqlite/base.mjs \
        respaldar --db /app/data/torqvoice.db --destino /app/data/.respaldo.db </dev/null >&2 || return 1
    else
      runuser -u "$USUARIO" -- "$(node_de "$v")" --disable-warning=ExperimentalWarning "$TORQ_DIR/versiones/$v/app/tools/sqlite/base.mjs" \
        respaldar --db "$TORQ_DIR/datos/torqvoice.db" --destino "$copia" >&2 || return 1
    fi
    mv "$copia" "$1/base.db"
  elif [[ "$TIPO" == docker ]]; then docker exec torqvoice-db pg_dump -U torqvoice torqvoice > "$1/base.sql"
  else runuser -u postgres -- pg_dump torqvoice > "$1/base.sql"; fi
}
crear_respaldo(){   # crear_respaldo MOTIVO [completo] -> imprime la ruta
  local tmp archivo sub partes=(torqvoice)
  mkdir -p "$RESPALDOS" && chmod 700 "$RESPALDOS" || return 1
  tmp="$(mktemp -d "$RESPALDOS/.preparando.XXXXXX")" || return 1
  archivo="$RESPALDOS/torqvoice_${BASE}_$1_$(date +%Y-%m-%d_%H%M%S).tar.gz"
  mkdir "$tmp/torqvoice"
  if ! copiar_base "$tmp/torqvoice" || [[ ! -s "$tmp/torqvoice/base.db" && ! -s "$tmp/torqvoice/base.sql" ]]; then rm -rf "$tmp"; return 1; fi
  cp "$ENV_FILE" "$tmp/torqvoice/env"
  printf 'BASE=%s\nVERSION=%s\nFECHA=%s\n' "$BASE" "$(version_instalada)" "$(date '+%F %T')" > "$tmp/torqvoice/info"
  if [[ "${2:-}" == completo ]]; then
    sub="$(carpeta_uploads)"
    if [[ -n "$sub" && -d "$sub" ]]; then partes+=(-C "$sub" .); fi
  fi
  # Las fotos y archivos entran al respaldo dentro de «uploads/».
  if ! ( umask 077; tar -czf "$archivo" --transform 's,^\.,uploads,S' -C "$tmp" "${partes[@]}" ); then rm -rf "$tmp" "$archivo"; return 1; fi
  rm -rf "$tmp"
  printf '%s' "$archivo"
}
respaldar_torqvoice(){
  local r
  exigir_instalado || return 1
  info "Creando respaldo..."
  r="$(crear_respaldo manual completo)" || { fail "No se pudo crear el respaldo."; return 1; }
  ok "Respaldo: $r ($(du -h "$r" | cut -f1))"
  echo "Incluye la base de datos, las fotos y archivos, y las claves. Copia ese archivo"
  echo "a otro equipo de vez en cuando y guárdalo en un lugar seguro."
}
reponer_base(){   # reponer_base CARPETA DUEÑO
  local db="$TORQ_DIR/datos/torqvoice.db"
  if [[ "$BASE" == sqlite ]]; then
    [[ -s "$1/base.db" ]] || return 1
    cp "$1/base.db" "$db.nueva" && chown "$2" "$db.nueva" && rm -f "$db-wal" "$db-shm" && mv -f "$db.nueva" "$db"
    return
  fi
  [[ -s "$1/base.sql" ]] || return 1
  if [[ "$TIPO" == docker ]]; then
    dc up -d db && esperar_postgres \
      && docker exec torqvoice-db dropdb -U torqvoice --maintenance-db=postgres --if-exists --force torqvoice \
      && docker exec torqvoice-db createdb -U torqvoice --maintenance-db=postgres torqvoice \
      && docker exec -i torqvoice-db psql -U torqvoice -v ON_ERROR_STOP=1 -q torqvoice < "$1/base.sql" >/dev/null
  else
    runuser -u postgres -- dropdb --if-exists --force torqvoice \
      && runuser -u postgres -- createdb -O torqvoice -E UTF8 -T template0 torqvoice \
      && runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q torqvoice < "$1/base.sql" >/dev/null
  fi
}
reponer_respaldo(){   # reponer_respaldo ARCHIVO [solo-base]   (con TorqVoice detenido)
  local tmp sub dueno k valor r=0
  tmp="$(mktemp -d "$RESPALDOS/.reponiendo.XXXXXX")" || return 1
  tar -xzf "$1" -C "$tmp" --no-same-owner || { rm -rf "$tmp"; return 1; }
  if [[ "$TIPO" == docker ]]; then dueno="$UID_DOCKER:$UID_DOCKER"; else dueno="$USUARIO:$USUARIO"; fi
  reponer_base "$tmp/torqvoice" "$dueno" || r=1
  if (( r == 0 )) && [[ "${2:-}" != solo-base ]]; then
    sub="$(carpeta_uploads)"
    if [[ -d "$tmp/uploads" && -n "$sub" ]]; then { cp -a "$tmp/uploads/." "$sub/" && chown -R "$dueno" "$sub"; } || r=1; fi
    # Sin estas claves no se abren las conexiones guardadas ni la verificación en dos pasos.
    for k in BETTER_AUTH_SECRET INTEGRATIONS_ENCRYPTION_KEY; do
      valor="$(leer_clave "$tmp/torqvoice/env" "$k")"
      if [[ -n "$valor" ]]; then poner_clave "$ENV_FILE" "$k" "$valor"; fi
    done
  fi
  rm -rf "$tmp"
  return "$r"
}
restaurar_torqvoice(){
  local lista=() i op archivo datos b v actual
  exigir_instalado || return 1
  mapfile -t lista < <(find "$RESPALDOS" "$CARPETA_INICIAL" -maxdepth 1 -type f -name 'torqvoice_*.tar.gz' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | cut -f2- | awk '!v[$0]++')
  (( ${#lista[@]} )) || { fail "No hay respaldos en $RESPALDOS ni en esta carpeta."; return 1; }
  for i in "${!lista[@]}"; do echo "$((i + 1))) $(basename "${lista[$i]}")"; done
  read -rp "Respaldo a restaurar: " op || return 1
  if [[ ! "$op" =~ ^[1-9][0-9]{0,3}$ ]] || (( op > ${#lista[@]} )); then echo "Cancelado."; return 1; fi
  archivo="${lista[$((op - 1))]}"
  datos="$(tar -xzOf "$archivo" torqvoice/info 2>/dev/null)" || { fail "Ese archivo no es un respaldo de este script, o está dañado."; return 1; }
  b="$(sed -n 's/^BASE=//p' <<< "$datos")"; v="$(sed -n 's/^VERSION=//p' <<< "$datos")"
  [[ "$b" == "$BASE" ]] || { fail "Ese respaldo es de $b y aquí se usa $BASE: no son compatibles."; return 1; }
  actual="$(version_instalada)"
  if [[ "$(printf '%s\n%s\n' "$v" "$actual" | sort -V | tail -n1)" != "$actual" ]]; then
    fail "Ese respaldo es de la versión $v, más nueva que la instalada ($actual). Actualiza primero (7)."; return 1
  fi
  aviso "Los datos actuales se reemplazan por los del respaldo ($v)."
  read -rp "Escribe RESTAURAR para continuar: " op || return 1
  [[ "$op" == RESTAURAR ]] || { echo "Cancelado."; return 1; }
  actual="$(crear_respaldo antes-de-restaurar completo)" || { fail "No se pudo respaldar lo actual. No se cambió nada."; return 1; }
  ok "Lo actual quedó guardado en: $actual"
  detener
  if reponer_respaldo "$archivo" && arrancar; then ok "Restaurado."; return 0; fi
  aviso "No se pudo restaurar. Volviendo a lo que tenías..."
  detener
  if reponer_respaldo "$actual" && arrancar; then ok "Todo quedó como estaba."; else fail "Tampoco se pudo volver. Tus datos están en: $actual"; fi
  return 1
}

# --- Desinstalar --------------------------------------------------------------------------------
eliminar_todo(){
  if [[ "$TIPO" == docker ]]; then
    if [[ -f "$TORQ_DIR/docker-compose.yml" ]]; then dc down -v --remove-orphans; fi
    if [[ "$BASE" == postgres ]]; then docker image rm "$IMAGEN:latest" postgres:16-alpine >/dev/null 2>&1
    else imagenes_sqlite | xargs -r docker image rm >/dev/null 2>&1; fi
  else
    systemctl disable --now "$SERVICIO" >/dev/null 2>&1
    rm -f "$UNIDAD"; systemctl daemon-reload
    # Solo se borra la base si la creó esta instalación (dejó su dirección en .env).
    if [[ "$BASE" == postgres && -n "$(leer_clave "$ENV_FILE" DATABASE_URL)" ]]; then
      runuser -u postgres -- dropdb --if-exists --force torqvoice
      runuser -u postgres -- dropuser --if-exists torqvoice
    fi
    if id "$USUARIO" >/dev/null 2>&1; then userdel "$USUARIO" >/dev/null 2>&1; fi
  fi
  rm -rf "$TORQ_DIR"
}
desinstalar_torqvoice(){
  local op r
  exigir_instalado || return 1
  aviso "Se eliminará TorqVoice completo: programa, base de datos, fotos y archivos."
  if confirmar "¿Guardar antes un respaldo? (recomendado)"; then
    r="$(crear_respaldo antes-de-desinstalar completo)" || { fail "No se pudo respaldar. No se eliminó nada."; return 1; }
    ok "Respaldo: $r"
  fi
  read -rp "Escribe ELIMINAR para continuar: " op || return 1
  [[ "$op" == ELIMINAR ]] || { echo "Cancelado."; return 1; }
  eliminar_todo
  ok "TorqVoice eliminado"
  echo "Los respaldos siguen en $RESPALDOS."
  if [[ "$TIPO" == docker ]]; then echo "Docker sigue instalado."; elif [[ "$BASE" == postgres ]]; then echo "PostgreSQL sigue instalado."; fi
}

# --- Resto del menú --------------------------------------------------------------------------------
estado_torqvoice(){
  exigir_instalado || return 1
  if responde; then ok "TorqVoice funcionando"; else fail "TorqVoice no responde"; fi
  echo
  if [[ "$TIPO" == docker ]]; then
    docker ps -a --filter name=torqvoice
    echo; docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}' | grep -E 'NAME|torqvoice'
  else systemctl status "$SERVICIO" --no-pager -n 0; fi
  echo
  if [[ -f "$TORQ_DIR/datos/torqvoice.db" ]]; then du -h "$TORQ_DIR/datos/torqvoice.db"; fi
  free -h | head -n 2
}
reiniciar_torqvoice(){ exigir_instalado && arrancar; }
ver_logs(){
  exigir_instalado || return 1
  echo "(Ctrl+C para volver al menú)"
  trap ':' INT
  if [[ "$TIPO" == docker ]]; then dc logs -f --tail 100; else journalctl -u "$SERVICIO" -n 100 -f; fi
  trap - INT
}
mostrar_url(){
  exigir_instalado || return 1
  echo; printf '%s\n' "Abre TorqVoice en:  ${WHITE}$(leer_clave "$ENV_FILE" NEXT_PUBLIC_APP_URL | tr -d '"')${NC}"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
    aviso "El firewall (ufw) está activo. Para entrar desde otros equipos:  ufw allow $(puerto)/tcp"
  fi
}
cambiar_url(){
  exigir_instalado || return 1
  configurar_url "$(puerto)" || return 1
  poner_clave "$ENV_FILE" NEXT_PUBLIC_APP_URL "$URL"
  arrancar && ok "URL actualizada: $URL"
}
editar_env_torqvoice(){
  local r
  exigir_instalado || return 1
  "${EDITOR:-nano}" "$ENV_FILE" || { fail "No se pudo abrir el editor (instala nano: apt install nano)."; return 1; }
  read -rp "¿Reiniciar TorqVoice para aplicar los cambios? [S/n]: " r || return 0
  [[ "$r" =~ ^[nN]$ ]] || arrancar
}

# --- Adaptación a SQLite (archivos que se copian junto a Torqvoice) ----------------------------------
escribir_sqlite(){   # escribir_sqlite CARPETA
  mkdir -p "$1" || return 1
  cat > "$1/adaptador.mjs" <<'FIN_ADAPTADOR_MJS' || return 1
/**
 * Adaptador de Prisma que guarda los datos de Torqvoice en un archivo SQLite.
 *
 * Se presenta ante Prisma como PostgreSQL (así el esquema y el código oficial
 * no cambian) y traduce cada instrucción con traductor.mjs. Usa el SQLite que
 * viene dentro de Node: no hay nada que instalar.
 *
 * Adaptación local; no es parte del programa original.
 */
import { DatabaseSync } from 'node:sqlite'
import { ColumnTypeEnum, DriverAdapterError } from '@prisma/driver-adapter-utils'
import { fechaHora, leerFecha, registrarFunciones } from './funciones.mjs'
import { traducir } from './traductor.mjs'

const NOMBRE = 'torqvoice-sqlite'
const MAX_PREPARADAS = 400

/** `file:C:/carpeta/base.db` o una ruta simple. */
export function rutaDeBase(url) {
  if (!url) throw new Error('Falta DATABASE_URL (file:ruta/torqvoice.db)')
  if (/^postgres(ql)?:/i.test(url)) throw new Error('Esta copia de Torqvoice usa SQLite: DATABASE_URL debe empezar con file:')
  return decodeURIComponent(url.replace(/^file:(\/\/(?=\/))?/i, '').replace(/^\/(?=[A-Za-z]:)/, ''))
}

// ---------------------------------------------------------------- conexión ---

function abrir(ruta, opciones = {}) {
  const db = new DatabaseSync(ruta, opciones)
  db.exec('PRAGMA busy_timeout = 5000')
  registrarFunciones(db)
  return db
}

/** Qué columnas hay, para ordenar textos y completar valores por defecto. */
function leerColumnas(db) {
  const c = { texto: new Set(), listas: new Set(), todas: new Set(), anulables: new Set(), defectos: new Map() }
  for (const { name: tabla } of db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").all()) {
    for (const col of db.prepare(`PRAGMA table_info("${tabla}")`).all()) {
      c.todas.add(col.name)
      if (col.type === 'TEXT') c.texto.add(col.name)
      if (col.type === 'TEXT_ARRAY') c.listas.add(col.name)
      if (!col.notnull) c.anulables.add(col.name)
      if (col.dflt_value !== null) c.defectos.set(`${tabla}.${col.name}`, `(${col.dflt_value})`)
    }
  }
  return c
}

class Archivo {
  constructor(ruta) {
    this.ruta = ruta
    this.escritor = abrir(ruta)
    this.escritor.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON')
    // Lo que se lee fuera de una transacción ve solo lo ya confirmado, igual
    // que con otra conexión de PostgreSQL.
    this.lector = abrir(ruta, { readOnly: true })
    this.preparadas = new Map([[this.escritor, new Map()], [this.lector, new Map()]])
    this.traducciones = new Map()
    this.columnas = leerColumnas(this.escritor)
    this.contexto = {
      columnas: this.columnas,
      valorPorDefecto: (tabla, columna) => this.columnas.defectos.get(`${tabla}.${columna}`),
    }
    this.turno = Promise.resolve()
  }

  /** Espera el turno para escribir. Devuelve la función que lo suelta. */
  async tomarTurno(motivo) {
    let soltar
    const anterior = this.turno
    this.turno = new Promise((r) => { soltar = r })
    const aviso = setTimeout(() => {
      console.warn(`[sqlite] una escritura lleva 4 s esperando turno: ${motivo.slice(0, 160)}`)
    }, 4000)
    aviso.unref?.()
    await anterior
    clearTimeout(aviso)
    return soltar
  }

  traducir(sql) {
    let t = this.traducciones.get(sql)
    if (!t) {
      t = traducir(sql, this.contexto)
      if (this.traducciones.size > 2000) this.traducciones.clear()
      this.traducciones.set(sql, t)
    }
    return t
  }

  preparar(con, sql) {
    const cache = this.preparadas.get(con)
    let p = cache.get(sql)
    if (p) {
      cache.delete(sql)
    } else {
      const st = con.prepare(sql)
      st.setReadBigInts(true)
      st.setReturnArrays(true)
      const usados = [...sql.matchAll(/\?(\d+)/g)].map((m) => Number(m[1]))
      p = { st, cuantos: usados.length ? Math.max(...usados) : 0 }
      if (cache.size >= MAX_PREPARADAS) cache.delete(cache.keys().next().value)
    }
    cache.set(sql, p)
    return p
  }

  olvidarPreparadas() {
    this.preparadas.set(this.escritor, new Map())
  }

  cerrar() {
    this.preparadas.clear()
    this.lector.close()
    this.escritor.close()
  }
}

const compartidos = (globalThis.__torqvoiceSqlite ??= new Map())
function archivo(ruta) {
  let a = compartidos.get(ruta)
  if (!a) {
    a = new Archivo(ruta)
    compartidos.set(ruta, a)
  }
  return a
}

// -------------------------------------------------------------- parámetros ---

function parametro(v, tipo) {
  if (v === null || v === undefined) return null
  if (Array.isArray(v)) {
    return JSON.stringify(v.map((x) => {
      const y = parametro(x, tipo)
      return typeof y === 'bigint' ? Number(y) : y
    }))
  }
  const escalar = tipo?.scalarType
  if (v instanceof Date || (typeof v === 'string' && escalar === 'datetime')) {
    const d = leerFecha(v)
    if (!d) return null
    return tipo?.dbType === 'DATE' ? fechaHora(d).slice(0, 10) : fechaHora(d)
  }
  if (typeof v === 'boolean') return v ? 1n : 0n
  if (typeof v === 'number') {
    return Number.isSafeInteger(v) && escalar !== 'float' && escalar !== 'decimal' ? BigInt(v) : v
  }
  if (typeof v === 'string') {
    if (escalar === 'bytes') return Buffer.from(v, 'base64')
    if (escalar === 'decimal' || escalar === 'float') return Number(v)
    if ((escalar === 'bigint' || escalar === 'int') && /^-?\d+$/.test(v)) return BigInt(v)
    return v
  }
  if (typeof v === 'bigint' || ArrayBuffer.isView(v)) return v
  return JSON.stringify(v)
}

// -------------------------------------------------------------- resultados ---

const FECHA_GUARDADA = /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}$/

function tipoDeclarado(t) {
  if (!t) return null
  if (t === 'TEXT') return ColumnTypeEnum.Text
  if (t === 'TIMESTAMP_TEXT') return ColumnTypeEnum.DateTime
  if (t === 'DATE_TEXT') return ColumnTypeEnum.Date
  if (t === 'BOOLEAN') return ColumnTypeEnum.Boolean
  if (t === 'INTEGER') return ColumnTypeEnum.Int32
  if (t === 'BIGINT') return ColumnTypeEnum.Int64
  if (t === 'DOUBLE PRECISION') return ColumnTypeEnum.Double
  if (t === 'JSON_TEXT') return ColumnTypeEnum.Json
  if (t === 'TEXT_ARRAY') return ColumnTypeEnum.TextArray
  if (t === 'BLOB') return ColumnTypeEnum.Bytes
  if (t.startsWith('DECIMAL')) return ColumnTypeEnum.Numeric
  return null
}

/** Una expresión no tiene tipo declarado en SQLite: se deduce de sus valores. */
function tipoDeducido(filas, c) {
  let tipo = null
  for (const f of filas) {
    const v = f[c]
    if (v === null) continue
    if (typeof v === 'number') return ColumnTypeEnum.Double
    if (typeof v === 'bigint') {
      const grande = v > 2147483647n || v < -2147483648n
      if (tipo === null || grande) tipo = grande ? ColumnTypeEnum.Int64 : ColumnTypeEnum.Int32
    } else if (typeof v === 'string') {
      return FECHA_GUARDADA.test(v) ? ColumnTypeEnum.DateTime : ColumnTypeEnum.Text
    } else return ColumnTypeEnum.Bytes
  }
  return tipo ?? ColumnTypeEnum.Text
}

function valor(v, tipo) {
  if (v === null) return null
  switch (tipo) {
    case ColumnTypeEnum.DateTime: return `${String(v).replace(' ', 'T')}+00:00`
    case ColumnTypeEnum.Boolean: return Number(v) !== 0
    case ColumnTypeEnum.Int32: case ColumnTypeEnum.Double: return Number(v)
    case ColumnTypeEnum.TextArray: return JSON.parse(v)
    case ColumnTypeEnum.Bytes: return v
    default: return String(v)
  }
}

function resultado(columnas, filas) {
  const visibles = columnas.map((_, i) => i).filter((i) => columnas[i].name !== '__fila')
  const tipos = visibles.map((i) => tipoDeclarado(columnas[i].type) ?? tipoDeducido(filas, i))
  return {
    columnNames: visibles.map((i) => columnas[i].name),
    columnTypes: tipos,
    rows: filas.map((f) => visibles.map((i, k) => valor(f[i], tipos[k]))),
  }
}

// ----------------------------------------------------------------- errores ---

function traducirError(error) {
  const mensaje = String(error?.message ?? error)
  const codigo = error?.errcode
  if (codigo === undefined) return null
  const campos = () => {
    const lista = mensaje.split('constraint failed: ')[1]
    if (!lista) return { tabla: undefined, fields: undefined }
    const partes = lista.split(',').map((x) => x.trim())
    return { tabla: partes[0].split('.')[0], fields: partes.map((x) => x.split('.').pop()) }
  }
  switch (codigo) {
    case 2067: case 1555: case 2579: {
      const { tabla, fields } = campos()
      const indice = codigo === 1555 ? `${tabla}_pkey` : `${tabla}_${fields?.join('_')}_key`
      return {
        originalCode: '23505',
        originalMessage: `duplicate key value violates unique constraint "${indice}"`,
        kind: 'UniqueConstraintViolation',
        constraint: fields && { fields },
      }
    }
    case 1299: {
      const { fields } = campos()
      return { originalCode: '23502', originalMessage: mensaje, kind: 'NullConstraintViolation', constraint: fields && { fields } }
    }
    case 787: case 1811:
      return { originalCode: '23503', originalMessage: mensaje, kind: 'ForeignKeyConstraintViolation', constraint: undefined }
    case 5: case 6: case 261: case 517:
      return { originalCode: '40001', originalMessage: mensaje, kind: 'TransactionWriteConflict' }
  }
  const tabla = /no such table: (?:main\.)?(\S+)/.exec(mensaje)?.[1]
  if (tabla) return { originalCode: '42P01', originalMessage: mensaje, kind: 'TableDoesNotExist', table: tabla }
  const columna = /no such column: (\S+)/.exec(mensaje)?.[1]
  if (columna) return { originalCode: '42703', originalMessage: mensaje, kind: 'ColumnNotFound', column: columna }
  return {
    originalCode: codigo === 275 ? '23514' : `SQLITE_${codigo}`,
    originalMessage: mensaje,
    kind: 'postgres',
    code: codigo === 275 ? '23514' : `SQLITE_${codigo}`,
    severity: 'ERROR',
    message: mensaje,
    detail: undefined,
    column: undefined,
    hint: undefined,
  }
}

// --------------------------------------------------------------- ejecución ---

/**
 * UPDATE t AS p SET ... FROM t AS prev ... RETURNING (con valores de prev).
 * SQLite no devuelve los valores anteriores: se leen antes de cambiar la fila.
 */
const CON_ANTERIOR =
  /^UPDATE "public"\."(\w+)" AS (\w+) SET ([\s\S]+) FROM "public"\."\1" AS (\w+) WHERE ([\s\S]+) RETURNING ([\s\S]+)$/i

function actualizarConAnterior(a, con, m, args) {
  const [, tabla, p, cambios, prev, filtro, devuelve] = m
  const correr = (sql, valores) => {
    const { st, cuantos } = a.preparar(con, a.traducir(sql).sql)
    return { filas: st.all(...valores.slice(0, cuantos)), columnas: st.columns() }
  }
  const antes = correr(`SELECT ${prev}.* FROM "public"."${tabla}" AS ${p}, "public"."${tabla}" AS ${prev} WHERE ${filtro}`, args)
  correr(`UPDATE "public"."${tabla}" AS ${p} SET ${cambios} FROM "public"."${tabla}" AS ${prev} WHERE ${filtro}`, args)
  const n = args.length
  const viejas = antes.columnas.map((c, i) => `$${n + i + 1} AS "${c.name}"`).join(', ')
  const salida = { filas: [], columnas: [] }
  for (const fila of antes.filas) {
    const r = correr(
      `SELECT ${devuelve} FROM "public"."${tabla}" AS ${p}, (SELECT ${viejas}) AS ${prev} WHERE ${p}."id" = ${prev}."id"`,
      [...args, ...fila]
    )
    salida.filas.push(...r.filas)
    salida.columnas = r.columnas
  }
  return salida
}

class Consultable {
  provider = 'postgres'
  adapterName = NOMBRE

  constructor(a) {
    this.archivo = a
  }

  ejecutar(con, consulta, t, soloContar) {
    const a = this.archivo
    try {
      const args = consulta.args.map((v, i) => parametro(v, consulta.argTypes?.[i]))
      if (!t.lectura && /\bprev\b/.test(consulta.sql)) {
        const m = CON_ANTERIOR.exec(consulta.sql.trim().replace(/\s+/g, ' '))
        if (m && new RegExp(`\\b${m[4]}\\.`).test(m[6])) {
          const r = actualizarConAnterior(a, con, m, args)
          return soloContar ? r.filas.length : resultado(r.columnas, r.filas)
        }
      }
      if (t.orden === 'vista') {
        con.exec(`DROP VIEW IF EXISTS temp."${t.vista}"`)
        con.exec(t.sql)
        this.hayVistas = true
        return soloContar ? 0 : resultado([], [])
      }
      const { st, cuantos } = a.preparar(con, t.sql)
      const usados = args.slice(0, cuantos)
      if (soloContar) {
        if (t.lectura) return st.all(...usados).length
        return Number(st.run(...usados).changes)
      }
      const filas = st.all(...usados)
      return resultado(st.columns(), filas)
    } catch (error) {
      if (process.env.TORQVOICE_SQL_LOG) {
        console.error(`[sqlite] ${error?.message}\n  original:  ${consulta.sql}\n  traducida: ${t.sql}`)
      }
      const causa = traducirError(error)
      if (!causa) throw error
      throw new DriverAdapterError(causa)
    }
  }

  async queryRaw(consulta) {
    return this.correr(consulta, false)
  }

  async executeRaw(consulta) {
    return this.correr(consulta, true)
  }
}

class Transaccion extends Consultable {
  constructor(a, opciones, soltar) {
    super(a)
    this.options = opciones
    this.soltar = soltar
    this.abierta = true
  }

  async correr(consulta, soloContar) {
    const con = this.archivo.escritor
    const t = this.archivo.traducir(consulta.sql)
    const vacio = soloContar ? 0 : resultado([], [])
    switch (t.orden) {
      case 'nada':
        return vacio
      case 'solo-lectura':
        con.exec('PRAGMA query_only = ON')
        this.soloLectura = true
        return vacio
      case 'borrar-vistas':
        this.limpiar()
        return vacio
      case 'commit':
      case 'rollback':
        this.limpiar(false)
        if (this.abierta) con.exec(t.sql)
        this.abierta = false
        return vacio
      default:
        if (!this.abierta) throw new DriverAdapterError({ kind: 'TransactionAlreadyClosed', cause: 'La transacción ya terminó' })
        return this.ejecutar(con, consulta, t, soloContar)
    }
  }

  /** Quita el modo de solo lectura y las vistas temporales de esta transacción. */
  limpiar(borrarVistas = true) {
    const con = this.archivo.escritor
    if (this.soloLectura) {
      con.exec('PRAGMA query_only = OFF')
      this.soloLectura = false
    }
    if (this.hayVistas && borrarVistas) {
      for (const { name } of con.prepare("SELECT name FROM temp.sqlite_master WHERE type = 'view'").all()) {
        con.exec(`DROP VIEW IF EXISTS temp."${name}"`)
      }
      this.archivo.olvidarPreparadas()
      this.hayVistas = false
    }
  }

  terminar(sql) {
    if (!this.soltar) return
    try {
      this.limpiar(false)
      if (this.abierta) this.archivo.escritor.exec(sql)
    } finally {
      this.abierta = false
      try {
        this.limpiar()
      } finally {
        const soltar = this.soltar
        this.soltar = null
        soltar()
      }
    }
  }

  // Prisma envía COMMIT o ROLLBACK como instrucción y luego llama aquí. Si algo
  // quedó abierto, se deshace: nunca se confirma sin que Prisma lo haya pedido.
  async commit() {
    this.terminar('ROLLBACK')
  }

  async rollback() {
    this.terminar('ROLLBACK')
  }

  async createSavepoint(nombre) {
    this.archivo.escritor.exec(`SAVEPOINT "${nombre}"`)
  }

  async rollbackToSavepoint(nombre) {
    this.archivo.escritor.exec(`ROLLBACK TO SAVEPOINT "${nombre}"`)
  }

  async releaseSavepoint(nombre) {
    this.archivo.escritor.exec(`RELEASE SAVEPOINT "${nombre}"`)
  }
}

class Adaptador extends Consultable {
  async correr(consulta, soloContar) {
    const t = this.archivo.traducir(consulta.sql)
    if (t.orden !== 'sql') return soloContar ? 0 : resultado([], [])
    if (t.lectura) return this.ejecutar(this.archivo.lector, consulta, t, soloContar)
    const soltar = await this.archivo.tomarTurno(consulta.sql)
    try {
      return this.ejecutar(this.archivo.escritor, consulta, t, soloContar)
    } finally {
      soltar()
    }
  }

  async startTransaction() {
    const soltar = await this.archivo.tomarTurno('transacción')
    try {
      this.archivo.escritor.exec('BEGIN IMMEDIATE')
      return new Transaccion(this.archivo, { usePhantomQuery: false }, soltar)
    } catch (error) {
      soltar()
      const causa = traducirError(error)
      throw causa ? new DriverAdapterError(causa) : error
    }
  }

  async executeScript(guion) {
    this.archivo.escritor.exec(guion)
  }

  getConnectionInfo() {
    return { schemaName: 'public', supportsRelationJoins: false }
  }

  async dispose() {
    compartidos.delete(this.archivo.ruta)
    this.archivo.cerrar()
  }

  underlyingDriver() {
    return this.archivo.escritor
  }
}

/** Mismo nombre y forma que el adaptador oficial, para no tocar a quien lo usa. */
export class PrismaPg {
  provider = 'postgres'
  adapterName = NOMBRE

  constructor(config) {
    this.url = typeof config === 'string' ? config : config?.connectionString
  }

  async connect() {
    return new Adaptador(archivo(rutaDeBase(this.url)))
  }

  async connectToShadowDb() {
    throw new Error('La copia con SQLite no usa migraciones de Prisma')
  }
}
FIN_ADAPTADOR_MJS
  cat > "$1/aplicar.mjs" <<'FIN_APLICAR_MJS' || return 1
/**
 * Hace que Torqvoice, tal como lo publican sus autores (ya compilado), guarde
 * los datos en SQLite. No compila nada: cambia el único punto del programa
 * donde se abre la base de datos.
 *
 *   node aplicar.mjs <carpeta app>
 *
 * Se puede repetir. Si una versión nueva cambió ese punto, se detiene con un
 * error y no se modifica ningún archivo.
 */
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { leerComprobaciones, leerEsquema, leerMigraciones } from './base.mjs'

const app = path.resolve(process.argv[2] ?? '')
const ABRIR = /new [\w$]+\.[\w$]+\(\{connectionString:process\.env\.DATABASE_URL,/g
const NUEVO_ABRIR = 'new globalThis.__TorqvoiceSqlite({connectionString:process.env.DATABASE_URL,'
const CLIENTE = /(new [\w$]+\.[\w$]+\(\{adapter:[\w$]+,)(log:)/g
// Con SQLite se escribe de a uno: se da más tiempo para esperar el turno.
const ESPERA = 'transactionOptions:{maxWait:2e4,timeout:2e4},'

try {
  // 1) El programa compilado
  const servidor = path.join(app, '.next', 'server')
  const cambios = []
  let listos = 0
  for (const e of readdirSync(servidor, { recursive: true, withFileTypes: true })) {
    if (!e.isFile() || !e.name.endsWith('.js')) continue
    const ruta = path.join(e.parentPath, e.name)
    const s = readFileSync(ruta, 'utf8')
    if (!s.includes('connectionString:process.env.DATABASE_URL')) continue
    if (s.includes(NUEVO_ABRIR)) { listos++; continue }
    const abre = s.match(ABRIR)?.length ?? 0
    const cliente = s.match(CLIENTE)?.length ?? 0
    if (abre !== 1 || cliente !== 1) throw new Error(`esta versión abre la base de datos de otra forma (${e.name}: ${abre}/${cliente})`)
    cambios.push([ruta, s.replace(ABRIR, () => NUEVO_ABRIR).replace(CLIENTE, (_, a, b) => a + ESPERA + b)])
  }
  if (cambios.length + listos === 0) throw new Error('no se encontró dónde abre la base de datos esta versión')

  // 2) El esquema oficial, que base.mjs convierte en tablas de SQLite
  const herramientas = path.join(app, 'tools')
  const esquema = execFileSync(
    process.execPath,
    [path.join(herramientas, 'node_modules', 'prisma', 'build', 'index.js'), 'migrate', 'diff', '--from-empty', '--to-schema', 'prisma/schema', '--script'],
    {
      cwd: herramientas,
      encoding: 'utf8',
      maxBuffer: 64 * 1024 * 1024,
      env: { ...process.env, DATABASE_URL: 'postgresql://sin-uso:sin-uso@127.0.0.1:1/sin-uso', PRISMA_HIDE_UPDATE_MESSAGE: '1', CHECKPOINT_DISABLE: '1' },
      stdio: ['ignore', 'pipe', 'inherit'],
    }
  )
  const { tablas } = leerEsquema(esquema, leerComprobaciones(leerMigraciones(app)))
  if (tablas.size < 50) throw new Error(`el esquema salió incompleto (${tablas.size} tablas)`)

  // 3) Recién ahora se escribe
  mkdirSync(path.join(app, 'prisma', 'sqlite'), { recursive: true })
  writeFileSync(path.join(app, 'prisma', 'sqlite', 'esquema-postgres.sql'), esquema)
  for (const [ruta, s] of cambios) writeFileSync(ruta, s)
  writeFileSync(
    path.join(app, 'MODIFICADO_SQLITE.md'),
    `# Copia modificada de Torqvoice\n\n` +
      `Este programa es Torqvoice (https://github.com/Torqvoice/torqvoice), bajo la Elastic License 2.0 (ver LICENSE).\n\n` +
      `**Fue modificado** para guardar los datos en SQLite en lugar de PostgreSQL. No es una versión oficial ni tiene soporte de sus autores.\n`
  )
  console.log(`Torqvoice adaptado a SQLite: ${tablas.size} tablas, ${cambios.length + listos} puntos de conexión.`)
} catch (e) {
  console.error(`ERROR: la adaptación a SQLite no calza: ${e.message}`)
  process.exitCode = 1
}
FIN_APLICAR_MJS
  cat > "$1/base.mjs" <<'FIN_BASE_MJS' || return 1
/**
 * Crea, actualiza, respalda y revisa la base SQLite de Torqvoice.
 *
 *   node base.mjs preparar  --app <carpeta app> --db <archivo>
 *   node base.mjs respaldar --db <archivo> --destino <archivo>
 *   node base.mjs revisar   --db <archivo>
 *
 * El esquema sale del oficial (prisma/sqlite/esquema-postgres.sql, escrito por
 * adaptar.mjs). Adaptación local; no es parte del programa original.
 */
import { existsSync, mkdirSync, readFileSync, readdirSync } from 'node:fs'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { pathToFileURL } from 'node:url'
import { registrarFunciones } from './funciones.mjs'
import { interno, traducir } from './traductor.mjs'

const { leer, agrupar, escribir, porComas, es, esGrupo, sinComillas } = interno
const q = (n) => `"${n.replaceAll('"', '""')}"`
const META = '_torqvoice_sqlite'

// ------------------------------------------------------- leer PostgreSQL -----

/** Separa instrucciones respetando textos, comentarios y bloques $$...$$. */
export function separar(sql) {
  const partes = []
  let ini = 0
  for (let i = 0; i < sql.length; i++) {
    const c = sql[i]
    if (c === "'" || c === '"') {
      i = sql.indexOf(c, i + 1)
      if (i < 0) break
    } else if (c === '-' && sql[i + 1] === '-') {
      i = sql.indexOf('\n', i)
      if (i < 0) break
    } else if (c === '/' && sql[i + 1] === '*') {
      i = sql.indexOf('*/', i) + 1
      if (i < 1) break
    } else if (c === '$') {
      const marca = /^\$[A-Za-z_]*\$/.exec(sql.slice(i, i + 40))?.[0]
      if (marca) i = sql.indexOf(marca, i + marca.length) + marca.length - 1
    } else if (c === ';') {
      partes.push(sql.slice(ini, i))
      ini = i + 1
    }
  }
  partes.push(sql.slice(ini))
  return partes.map((p) => p.replace(/^(\s*--[^\n]*\n)+/, '').trim()).filter((p) => p.replace(/--[^\n]*/g, '').trim())
}

function tipoSqlite(nodos) {
  const texto = escribir(nodos).trim().toUpperCase()
  if (/\[\]$/.test(texto)) {
    if (!/^(TEXT|VARCHAR|CHARACTER)/.test(texto)) throw new Error(`Tipo de lista no admitido: ${texto}`)
    return 'TEXT_ARRAY'
  }
  if (/^(TEXT|VARCHAR|CHAR|CHARACTER|UUID|CITEXT)\b/.test(texto)) return 'TEXT'
  if (/^(INTEGER|INT|INT4|SMALLINT|INT2)$/.test(texto)) return 'INTEGER'
  if (/^(BIGINT|INT8)$/.test(texto)) return 'BIGINT'
  if (/^(DOUBLE PRECISION|REAL|FLOAT)/.test(texto)) return 'DOUBLE PRECISION'
  if (/^BOOL/.test(texto)) return 'BOOLEAN'
  if (/^TIMESTAMP/.test(texto)) return 'TIMESTAMP_TEXT'
  if (/^DATE$/.test(texto)) return 'DATE_TEXT'
  if (/^JSONB?$/.test(texto)) return 'JSON_TEXT'
  if (/^BYTEA$/.test(texto)) return 'BLOB'
  if (/^(DECIMAL|NUMERIC)/.test(texto)) return texto.replace('NUMERIC', 'DECIMAL')
  throw new Error(`Tipo de columna no admitido: ${texto}`)
}

function valorPorDefecto(nodos) {
  const t = escribir(nodos).trim()
  if (/^(CURRENT_TIMESTAMP|now\(\))/i.test(t)) return "(strftime('%Y-%m-%d %H:%M:%f', 'now'))"
  if (/^ARRAY\[\]/i.test(t) || /^'\{\}'::text\[\]$/i.test(t)) return "'[]'"
  if (/^ARRAY\[/i.test(t)) {
    const valores = [...t.matchAll(/'((?:[^']|'')*)'/g)].map((m) => m[1].replaceAll("''", "'"))
    return `'${JSON.stringify(valores).replaceAll("'", "''")}'`
  }
  if (/^(true|false)$/i.test(t)) return t.toLowerCase() === 'true' ? '1' : '0'
  if (/^-?\d+(\.\d+)?$/.test(t)) return t
  const m = /^('(?:[^']|'')*')(::[a-z]+)?$/i.exec(t)
  if (m) return m[1]
  throw new Error(`Valor por defecto no admitido: ${t}`)
}

/** Lee el esquema completo que escribe Prisma y lo deja como tablas de SQLite. */
export function leerEsquema(sql, comprobaciones = []) {
  const tablas = new Map()
  const indices = new Map()
  for (const instruccion of separar(sql)) {
    const l = agrupar(leer(instruccion))
    if (es(l[0], 'CREATE') && es(l[1], 'SCHEMA', 'EXTENSION')) continue
    if (es(l[0], 'CREATE') && es(l[1], 'TABLE')) {
      const nombre = sinComillas(l[2])
      const tabla = { columnas: new Map(), reglas: [] }
      for (const p of porComas(l[3].hijos)) {
        if (es(p[0], 'CONSTRAINT')) {
          tabla.reglas.push(escribir(p).trim())
          continue
        }
        const corte = p.findIndex((n, i) => i > 1 && es(n, 'NOT', 'NULL', 'DEFAULT', 'PRIMARY', 'UNIQUE'))
        const tipo = tipoSqlite(p.slice(1, corte < 0 ? undefined : corte))
        const resto = corte < 0 ? [] : p.slice(corte)
        const d = resto.findIndex((n) => es(n, 'DEFAULT'))
        tabla.columnas.set(sinComillas(p[0]), {
          tipo,
          obligatoria: resto.some((n, i) => es(n, 'NOT') && es(resto[i + 1], 'NULL')),
          defecto: d < 0 ? null : valorPorDefecto(resto.slice(d + 1)),
        })
      }
      tablas.set(nombre, tabla)
      continue
    }
    if (es(l[0], 'CREATE') && (es(l[1], 'INDEX') || (es(l[1], 'UNIQUE') && es(l[2], 'INDEX')))) {
      const u = es(l[1], 'UNIQUE') ? 1 : 0
      const nombre = sinComillas(l[2 + u])
      if (l.some((n) => es(n, 'USING')) && !/USING BTREE/i.test(instruccion)) continue // GIN y otros: solo velocidad
      const g = l.findIndex((n) => esGrupo(n))
      indices.set(nombre, {
        tabla: sinComillas(l[g - 1]),
        sql: `CREATE ${u ? 'UNIQUE ' : ''}INDEX ${q(nombre)} ON ${q(sinComillas(l[g - 1]))}${escribir([{ ...l[g], antes: '' }, ...l.slice(g + 1)])}`,
      })
      continue
    }
    if (es(l[0], 'ALTER') && es(l[1], 'TABLE') && es(l[3], 'ADD') && es(l[4], 'CONSTRAINT') && es(l[6], 'FOREIGN')) {
      tablas.get(sinComillas(l[2])).reglas.push(escribir(l.slice(4)).trim())
      continue
    }
    throw new Error(`Instrucción de esquema no reconocida: ${instruccion.slice(0, 160)}`)
  }
  for (const { tabla, regla } of comprobaciones) if (tablas.has(tabla)) tablas.get(tabla).reglas.push(regla)
  for (const [nombre, t] of tablas) {
    const columnas = [...t.columnas].map(
      ([c, d]) => `${q(c)} ${d.tipo}${d.obligatoria ? ' NOT NULL' : ''}${d.defecto === null ? '' : ` DEFAULT ${d.defecto}`}`
    )
    t.sql = (n) => `CREATE TABLE ${q(n)} (\n  ${[...columnas, ...t.reglas].join(',\n  ')}\n)`
    t.definicion = t.sql(nombre)
  }
  return { tablas, indices }
}

/** Reglas CHECK escritas a mano en las migraciones: Prisma no las conoce. */
export function leerComprobaciones(migraciones) {
  const reglas = new Map()
  for (const { sql } of migraciones) {
    for (const instruccion of separar(sql)) {
      const m = /^(?:CREATE TABLE(?: IF NOT EXISTS)?|ALTER TABLE(?: ONLY)?)\s+(?:"public"\.)?"(\w+)"/i.exec(instruccion)
      if (!m) continue
      for (const b of instruccion.matchAll(/DROP CONSTRAINT (?:IF EXISTS )?"(\w+)"/gi)) reglas.delete(b[1])
      for (const c of instruccion.matchAll(/CONSTRAINT\s+"(\w+)"\s+CHECK\s*\(/gi)) {
        let nivel = 0
        let i = c.index + c[0].length - 1
        const ini = i
        for (; i < instruccion.length; i++) {
          if (instruccion[i] === '(') nivel++
          else if (instruccion[i] === ')' && --nivel === 0) break
        }
        const cuerpo = traducir(`SELECT ${instruccion.slice(ini, i + 1)}`).sql.replace(/^SELECT /, '')
        reglas.set(c[1], { tabla: m[1], regla: `CONSTRAINT "${c[1]}" CHECK ${cuerpo}` })
      }
    }
  }
  return [...reglas.values()]
}

export function leerMigraciones(app) {
  const carpeta = path.join(app, 'prisma', 'migrations')
  return readdirSync(carpeta, { withFileTypes: true })
    .filter((d) => d.isDirectory() && existsSync(path.join(carpeta, d.name, 'migration.sql')))
    .map((d) => ({ nombre: d.name, sql: readFileSync(path.join(carpeta, d.name, 'migration.sql'), 'utf8') }))
    .sort((a, b) => (a.nombre < b.nombre ? -1 : 1))
}

// ------------------------------------------------------- crear y actualizar --

/** Clasifica lo que una migración pendiente hace con los datos. */
export function pasosDeDatos(migraciones) {
  const pasos = []
  for (const { nombre, sql } of migraciones) {
    for (const instruccion of separar(sql)) {
      const limpio = instruccion.replace(/--[^\n]*/g, ' ').replace(/\s+/g, ' ').trim()
      if (/^(INSERT|UPDATE|DELETE|WITH)\b/i.test(limpio)) {
        pasos.push({ nombre, clase: 'datos', sql: limpio })
      } else if (/^ALTER TABLE .*\bRENAME\b/i.test(limpio)) {
        pasos.push({ nombre, clase: /RENAME CONSTRAINT/i.test(limpio) ? 'nada' : 'renombrar', sql: limpio })
      } else if (/^(DO|CREATE (OR REPLACE )?(FUNCTION|TRIGGER|PROCEDURE)|SELECT|TRUNCATE)\b/i.test(limpio)) {
        const sinReglas = limpio.replace(/ON (DELETE|UPDATE)/gi, '')
        if (/\b(INSERT|UPDATE|DELETE|FUNCTION|TRIGGER|TRUNCATE|PERFORM|EXECUTE)\b/i.test(sinReglas)) {
          pasos.push({ nombre, clase: 'desconocido', sql: limpio })
        }
      }
    }
  }
  return pasos
}

function abrir(ruta, opciones = {}) {
  const db = new DatabaseSync(ruta, opciones)
  db.exec('PRAGMA busy_timeout = 5000')
  registrarFunciones(db)
  return db
}

export function preparar({ app, db: ruta, avisar = console.log }) {
  const migraciones = leerMigraciones(app)
  const { tablas, indices } = leerEsquema(
    readFileSync(path.join(app, 'prisma', 'sqlite', 'esquema-postgres.sql'), 'utf8'),
    leerComprobaciones(migraciones)
  )
  mkdirSync(path.dirname(ruta), { recursive: true })
  const db = abrir(ruta)
  try {
    db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = OFF')
    db.exec('BEGIN IMMEDIATE')
    db.exec(`CREATE TABLE IF NOT EXISTS ${META} (clave TEXT PRIMARY KEY, valor TEXT NOT NULL)`)
    const leerMeta = (c) => db.prepare(`SELECT valor FROM ${META} WHERE clave = ?`).get(c)?.valor
    const guardar = db.prepare(`INSERT INTO ${META} VALUES (?, ?) ON CONFLICT(clave) DO UPDATE SET valor = excluded.valor`)
    const existentes = () =>
      new Set(db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite~_%' ESCAPE '~'").all()
        .map((r) => r.name).filter((n) => n !== META))
    const columnasDe = (t) => new Map(db.prepare(`PRAGMA table_info(${q(t)})`).all().map((c) => [c.name, c]))

    const definicion = JSON.stringify([[...tablas].map(([n, t]) => [n, t.definicion]), [...indices].map(([n, i]) => [n, i.sql])])
    if (leerMeta('esquema') === definicion) {
      guardar.run('migraciones', JSON.stringify(migraciones.map((m) => m.nombre)))
      db.exec('COMMIT')
      avisar('La base de datos ya está al día.')
      return { cambio: false }
    }

    const nueva = existentes().size === 0
    if (nueva) {
      for (const t of tablas.values()) db.exec(t.definicion)
    } else {
      const aplicadas = new Set(JSON.parse(leerMeta('migraciones') ?? '[]'))
      const pasos = pasosDeDatos(migraciones.filter((m) => !aplicadas.has(m.nombre)))
      const raro = pasos.find((p) => p.clase === 'desconocido')
      if (raro) throw new Error(`La migración ${raro.nombre} trae código de PostgreSQL que no se puede convertir solo: ${raro.sql.slice(0, 200)}`)

      for (const p of pasos.filter((x) => x.clase === 'renombrar')) db.exec(traducir(p.sql).sql)

      // Primero se agrega lo nuevo, para que los pasos de datos encuentren
      // tanto las columnas viejas como las nuevas.
      const antes = existentes()
      for (const [n, t] of tablas) {
        if (!antes.has(n)) {
          db.exec(t.definicion)
          continue
        }
        const hay = columnasDe(n)
        for (const [c, d] of t.columnas) {
          if (hay.has(c)) continue
          const fijo = d.defecto !== null && !d.defecto.startsWith('(') ? ` DEFAULT ${d.defecto}` : ''
          db.exec(`ALTER TABLE ${q(n)} ADD COLUMN ${q(c)} ${d.tipo}${fijo}`)
        }
      }

      const columnas = { texto: new Set(), todas: new Set(), anulables: new Set() }
      for (const p of pasos.filter((x) => x.clase === 'datos')) {
        try {
          db.prepare(traducir(p.sql, { columnas }).sql).run()
        } catch (e) {
          throw new Error(`No se pudieron convertir los datos (migración ${p.nombre}): ${e.message}`)
        }
      }

      for (const { name } of db.prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL").all()) {
        db.exec(`DROP INDEX ${q(name)}`)
      }
      for (const [n, t] of tablas) {
        if (!antes.has(n) || leerMeta(`tabla:${n}`) === t.definicion) continue
        const temporal = `_nueva_${n}`
        const hay = columnasDe(n)
        const comunes = [...t.columnas].filter(([c]) => hay.has(c))
        db.exec(t.sql(temporal))
        db.exec(
          `INSERT INTO ${q(temporal)} (${comunes.map(([c]) => q(c)).join(', ')}) SELECT ${comunes
            .map(([c, d]) => (d.obligatoria && d.defecto !== null ? `COALESCE(${q(c)}, ${d.defecto})` : q(c)))
            .join(', ')} FROM ${q(n)}`
        )
        db.exec(`DROP TABLE ${q(n)}`)
        db.exec('PRAGMA legacy_alter_table = ON')
        db.exec(`ALTER TABLE ${q(temporal)} RENAME TO ${q(n)}`)
        db.exec('PRAGMA legacy_alter_table = OFF')
        avisar(`Tabla actualizada: ${n}`)
      }
      for (const n of antes) {
        if (tablas.has(n)) continue
        db.exec(`DROP TABLE ${q(n)}`)
        db.prepare(`DELETE FROM ${META} WHERE clave = ?`).run(`tabla:${n}`)
        avisar(`Tabla retirada: ${n}`)
      }
    }

    for (const i of indices.values()) db.exec(i.sql)
    const rotas = db.prepare('PRAGMA foreign_key_check').all()
    if (rotas.length) throw new Error(`Quedarían ${rotas.length} registros sin su relación (tabla ${rotas[0].table}).`)
    for (const [n, t] of tablas) guardar.run(`tabla:${n}`, t.definicion)
    guardar.run('esquema', definicion)
    guardar.run('migraciones', JSON.stringify(migraciones.map((m) => m.nombre)))
    db.exec('COMMIT')
    avisar(nueva ? `Base de datos creada: ${tablas.size} tablas.` : 'Base de datos actualizada.')
    return { cambio: true, nueva }
  } catch (e) {
    try { db.exec('ROLLBACK') } catch { /* ya estaba cerrada */ }
    throw e
  } finally {
    db.close()
  }
}

/** Copia consistente, aunque Torqvoice esté en uso. */
export function respaldar({ db: ruta, destino }) {
  if (!existsSync(ruta)) throw new Error(`No existe la base de datos: ${ruta}`)
  if (existsSync(destino)) throw new Error(`Ya existe: ${destino}`)
  mkdirSync(path.dirname(destino), { recursive: true })
  const db = abrir(ruta)
  try {
    db.prepare('VACUUM INTO ?').run(destino)
  } finally {
    db.close()
  }
}

export function revisar({ db: ruta }) {
  const r = { ok: false }
  const db = abrir(ruta, { readOnly: true })
  try {
    r.ok = Object.values(db.prepare('PRAGMA quick_check').get())[0] === 'ok'
    const contar = (t) => {
      try { return db.prepare(`SELECT count(*) n FROM ${q(t)}`).get().n } catch { return 0 }
    }
    r.clientes = contar('customers')
    r.vehiculos = contar('vehicles')
    r.trabajos = contar('service_records')
    r.usuarios = contar('users') || contar('user')
  } finally {
    db.close()
  }
  return r
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [orden, ...resto] = process.argv.slice(2)
  const op = {}
  for (let i = 0; i < resto.length; i += 2) op[resto[i].replace(/^--/, '')] = resto[i + 1]
  try {
    if (orden === 'preparar') preparar(op)
    else if (orden === 'respaldar') respaldar(op)
    else if (orden === 'revisar') console.log(JSON.stringify(revisar(op)))
    else throw new Error('Uso: base.mjs preparar|respaldar|revisar')
  } catch (e) {
    if (orden === 'revisar') console.log(JSON.stringify({ ok: false, error: e.message }))
    else {
      console.error(`ERROR: ${e.message}`)
      process.exitCode = 1
    }
  }
}
FIN_BASE_MJS
  cat > "$1/cargar.mjs" <<'FIN_CARGAR_MJS' || return 1
// Se carga antes que Torqvoice (node --import): deja disponible la conexión a
// SQLite que usa el programa adaptado por aplicar.mjs.

import { PrismaPg } from './adaptador.mjs'

globalThis.__TorqvoiceSqlite = PrismaPg
FIN_CARGAR_MJS
  cat > "$1/entrada.sh" <<'FIN_ENTRADA_SH' || return 1
#!/bin/sh
# Arranque del contenedor con SQLite: pone al día la base y abre Torqvoice.
set -e
node --disable-warning=ExperimentalWarning tools/sqlite/base.mjs preparar --app /app --db /app/data/torqvoice.db
exec "$@"
FIN_ENTRADA_SH
  cat > "$1/funciones.mjs" <<'FIN_FUNCIONES_MJS' || return 1
/**
 * Funciones de PostgreSQL que Torqvoice usa y SQLite no trae.
 * Se registran en cada conexión. Adaptación local; no es parte del original.
 */

const dos = (n, z = 2) => String(n).padStart(z, '0')

/** Formato único de fecha y hora en la base: UTC, siempre con milisegundos. */
export function fechaHora(d) {
  return (
    `${dos(d.getUTCFullYear(), 4)}-${dos(d.getUTCMonth() + 1)}-${dos(d.getUTCDate())} ` +
    `${dos(d.getUTCHours())}:${dos(d.getUTCMinutes())}:${dos(d.getUTCSeconds())}.${dos(d.getUTCMilliseconds(), 3)}`
  )
}

/** Lee una fecha de la base o de un parámetro. Sin zona horaria se entiende UTC. */
export function leerFecha(v) {
  if (v === null || v === undefined || v === '') return null
  if (v instanceof Date) return v
  let s = String(v).trim().replace(' ', 'T')
  if (/^\d{4}-\d{2}-\d{2}$/.test(s)) s += 'T00:00:00Z'
  else if (!/(Z|[+-]\d{2}(:?\d{2})?)$/i.test(s)) s += 'Z'
  else if (/[+-]\d{2}$/.test(s)) s += ':00'
  const d = new Date(s)
  return Number.isNaN(d.getTime()) ? null : d
}

export function lista(v) {
  if (v === null || v === undefined) return null
  if (Array.isArray(v)) return v
  try {
    const r = JSON.parse(v)
    return Array.isArray(r) ? r : [r]
  } catch {
    return null
  }
}

// ------------------------------------------------------------ LIKE e ILIKE ---

const patrones = new Map()
const literal = (c) => c.replace(/[\\^$.*+?()[\]{}|/]/g, '\\$&')
function patron(p, escape) {
  const clave = `${escape}\u0000${p}`
  let r = patrones.get(clave)
  if (r) return r
  let s = ''
  for (let i = 0; i < p.length; i++) {
    const c = p[i]
    if (escape && c === escape && i + 1 < p.length) s += literal(p[++i])
    else if (c === '%') s += '[\\s\\S]*'
    else if (c === '_') s += '[\\s\\S]'
    else s += literal(c)
  }
  r = new RegExp(`^${s}$`, 'iu')
  if (patrones.size > 500) patrones.clear()
  patrones.set(clave, r)
  return r
}
export function parecido(p, v, escape = '\\') {
  if (p === null || v === null) return null
  return patron(String(p), escape).test(String(v)) ? 1 : 0
}

// ------------------------------------------------------ expresiones regulares

const regulares = new Map()
function regular(p, marcas) {
  const clave = `${marcas}/${p}`
  let r = regulares.get(clave)
  if (!r) {
    const js = String(p)
      .replaceAll('[:space:]', '\\s')
      .replaceAll('[:digit:]', '0-9')
      .replaceAll('[:alpha:]', 'A-Za-z')
      .replaceAll('[:alnum:]', 'A-Za-z0-9')
      .replaceAll('[:upper:]', 'A-Z')
      .replaceAll('[:lower:]', 'a-z')
      .replaceAll('[:punct:]', '!-\\/:-@\\[-`{-~')
    r = new RegExp(js, marcas)
    if (regulares.size > 500) regulares.clear()
    regulares.set(clave, r)
  }
  r.lastIndex = 0
  return r
}

// ------------------------------------------------------------------ fechas ---

const formatos = new Map()
function partesEnZona(d, zona) {
  let f = formatos.get(zona)
  if (!f) {
    f = new Intl.DateTimeFormat('en-US', {
      timeZone: zona, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric',
      hour: 'numeric', minute: 'numeric', second: 'numeric',
    })
    formatos.set(zona, f)
  }
  const p = {}
  for (const { type, value } of f.formatToParts(d)) p[type] = Number(value)
  return p
}

function enZona(v, zona) {
  const d = leerFecha(v)
  if (!d) return null
  const p = partesEnZona(d, zona)
  return fechaHora(new Date(Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second, d.getUTCMilliseconds())))
}

const MESES = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']
const DIAS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']

function semanaIso(d) {
  const t = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()))
  t.setUTCDate(t.getUTCDate() + 4 - (t.getUTCDay() || 7))
  return Math.ceil(((t - Date.UTC(t.getUTCFullYear(), 0, 1)) / 864e5 + 1) / 7)
}

function aTexto(v, formato) {
  if (v === null || formato === null) return null
  const d = leerFecha(v)
  if (!d) return String(v)
  return String(formato).replace(
    /YYYY|YY|Month|Mon|MM|DD|Day|Dy|HH24|HH12|HH|MI|SS|MS|AM|PM|IW|Q|"([^"]*)"/g,
    (t, fijo) => {
      switch (t) {
        case 'YYYY': return dos(d.getUTCFullYear(), 4)
        case 'YY': return dos(d.getUTCFullYear() % 100)
        case 'Month': return MESES[d.getUTCMonth()].padEnd(9)
        case 'Mon': return MESES[d.getUTCMonth()].slice(0, 3)
        case 'MM': return dos(d.getUTCMonth() + 1)
        case 'DD': return dos(d.getUTCDate())
        case 'Day': return DIAS[d.getUTCDay()].padEnd(9)
        case 'Dy': return DIAS[d.getUTCDay()].slice(0, 3)
        case 'HH24': return dos(d.getUTCHours())
        case 'HH12': case 'HH': return dos(d.getUTCHours() % 12 || 12)
        case 'MI': return dos(d.getUTCMinutes())
        case 'SS': return dos(d.getUTCSeconds())
        case 'MS': return dos(d.getUTCMilliseconds(), 3)
        case 'AM': case 'PM': return d.getUTCHours() < 12 ? 'AM' : 'PM'
        case 'IW': return dos(semanaIso(d))
        case 'Q': return String(Math.floor(d.getUTCMonth() / 3) + 1)
        default: return fijo ?? t
      }
    }
  )
}

function truncar(unidad, v) {
  const d = leerFecha(v)
  if (!d) return null
  const [a, m, dia, h, mi, s] = [d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate(), d.getUTCHours(), d.getUTCMinutes(), d.getUTCSeconds()]
  switch (String(unidad).toLowerCase()) {
    case 'year': return fechaHora(new Date(Date.UTC(a, 0, 1)))
    case 'quarter': return fechaHora(new Date(Date.UTC(a, m - (m % 3), 1)))
    case 'month': return fechaHora(new Date(Date.UTC(a, m, 1)))
    case 'week': return fechaHora(new Date(Date.UTC(a, m, dia - ((d.getUTCDay() + 6) % 7))))
    case 'day': return fechaHora(new Date(Date.UTC(a, m, dia)))
    case 'hour': return fechaHora(new Date(Date.UTC(a, m, dia, h)))
    case 'minute': return fechaHora(new Date(Date.UTC(a, m, dia, h, mi)))
    case 'second': return fechaHora(new Date(Date.UTC(a, m, dia, h, mi, s)))
    default: throw new Error(`date_trunc: unidad no admitida (${unidad})`)
  }
}

function extraer(campo, v) {
  const d = leerFecha(v)
  if (!d) return null
  switch (campo) {
    case 'year': return d.getUTCFullYear()
    case 'month': return d.getUTCMonth() + 1
    case 'day': return d.getUTCDate()
    case 'hour': return d.getUTCHours()
    case 'minute': return d.getUTCMinutes()
    case 'second': return d.getUTCSeconds() + d.getUTCMilliseconds() / 1000
    case 'dow': return d.getUTCDay()
    case 'isodow': return d.getUTCDay() || 7
    case 'week': return semanaIso(d)
    case 'quarter': return Math.floor(d.getUTCMonth() / 3) + 1
    case 'epoch': return d.getTime() / 1000
    default: throw new Error(`EXTRACT: campo no admitido (${campo})`)
  }
}

const MILISEGUNDOS = { week: 6048e5, day: 864e5, hour: 36e5, minute: 6e4, min: 6e4, second: 1e3, sec: 1e3 }
function sumarIntervalo(v, signo, intervalo) {
  const d = leerFecha(v)
  if (!d) return null
  const r = new Date(d)
  const s = signo === '-' ? -1 : 1
  let hubo = false
  for (const [, n, u] of String(intervalo).matchAll(/([+-]?\d+(?:\.\d+)?)\s*(year|month|mon|week|day|hour|minute|min|second|sec)s?/gi)) {
    hubo = true
    const c = s * Number(n)
    const unidad = u.toLowerCase()
    if (unidad === 'year' || unidad.startsWith('mon')) {
      const dia = r.getUTCDate()
      r.setUTCDate(1)
      r.setUTCMonth(r.getUTCMonth() + (unidad === 'year' ? 12 * c : c))
      const ultimo = new Date(Date.UTC(r.getUTCFullYear(), r.getUTCMonth() + 1, 0)).getUTCDate()
      r.setUTCDate(Math.min(dia, ultimo))
    } else {
      r.setTime(r.getTime() + c * MILISEGUNDOS[unidad])
    }
  }
  if (!hubo) throw new Error(`Intervalo no admitido: ${intervalo}`)
  return fechaHora(r)
}

// ----------------------------------------------------------------- números ---

/** Redondeo decimal como NUMERIC: 1,005 a dos decimales es 1,01. */
export function redondear(v, decimales = 0) {
  if (v === null) return null
  const n = Number(v)
  if (!Number.isFinite(n)) return n
  const exacto = Number(n.toPrecision(15))
  const [m, e = '0'] = String(Math.abs(exacto)).split('e')
  const corrido = Math.round(Number(`${m}e${Number(e) + Number(decimales)}`))
  const [m2, e2 = '0'] = String(corrido).split('e')
  return Math.sign(exacto) * Number(`${m2}e${Number(e2) - Number(decimales)}`)
}

// ------------------------------------------------------------------ orden ----

/**
 * Clave de orden alfabético: sin tildes ni mayúsculas, y el texto original al
 * final para que dos textos distintos nunca empaten.
 */
export function claveOrden(v) {
  if (typeof v !== 'string') return v
  return `${v.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase()}\u0001${v}`
}

// ------------------------------------------------------------------- JSON ----

function ruta(v, camino) {
  if (v === null || camino === null) return undefined
  let x
  try {
    x = JSON.parse(v)
  } catch {
    return undefined
  }
  for (const paso of lista(camino) ?? []) {
    if (x === null || typeof x !== 'object') return undefined
    x = Array.isArray(x) ? x.at(Number(paso)) : Object.hasOwn(x, paso) ? x[paso] : undefined
    if (x === undefined) return undefined
  }
  return x
}

function contieneJson(a, b) {
  if (Array.isArray(b)) return Array.isArray(a) && b.every((y) => a.some((x) => contieneJson(x, y)))
  if (b && typeof b === 'object') {
    return !!a && typeof a === 'object' && !Array.isArray(a) && Object.keys(b).every((k) => Object.hasOwn(a, k) && contieneJson(a[k], b[k]))
  }
  return Array.isArray(a) ? a.includes(b) : a === b
}

function trigramas(s) {
  const r = new Set()
  for (const p of String(s).toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean)) {
    const t = `  ${p} `
    for (let i = 0; i + 3 <= t.length; i++) r.add(t.slice(i, i + 3))
  }
  return r
}

// ---------------------------------------------------------------- registro ---

export function registrarFunciones(db) {
  const fija = (nombre, f) => db.function(nombre, { deterministic: true }, f)
  const varias = (nombre, f) => db.function(nombre, { deterministic: true, varargs: true }, f)

  fija('like', (p, v) => parecido(p, v))
  fija('like', (p, v, e) => parecido(p, v, e))
  fija('lower', (v) => (v === null ? null : String(v).toLowerCase()))
  fija('upper', (v) => (v === null ? null : String(v).toUpperCase()))
  fija('pg_like_any', (v, l) => (v === null ? null : (lista(l) ?? []).some((p) => parecido(p, v)) ? 1 : 0))
  fija('pg_like_all', (v, l) => (v === null ? null : (lista(l) ?? []).every((p) => parecido(p, v)) ? 1 : 0))
  fija('pg_orden', (v) => claveOrden(v))

  db.function('pg_now', () => fechaHora(new Date()))
  fija('pg_ts', (v) => { const d = leerFecha(v); return d ? fechaHora(d) : null })
  fija('pg_date', (v) => { const d = leerFecha(v); return d ? fechaHora(d).slice(0, 10) : null })
  fija('pg_tz', (v, z) => (v === null || z === null ? null : enZona(v, z)))
  fija('to_char', (v, f) => aTexto(v, f))
  fija('pg_date_trunc', (u, v) => truncar(u, v))
  fija('pg_extract', (c, v) => extraer(c, v))
  fija('pg_intervalo', (v, s, i) => sumarIntervalo(v, s, i))

  db.aggregate('pg_max_entero', {
    start: null,
    step: (m, v) => {
      if (v === null) return m
      const n = String(v).replace(/^0+(?=\d)/, '')
      return m === null || n.length > m.length || (n.length === m.length && n > m) ? n : m
    },
  })
  varias('pg_round', (v, n) => redondear(v, n ?? 0))
  varias('greatest', (...a) => a.reduce((m, x) => (x === null ? m : m === null || x > m ? x : m), null))
  varias('least', (...a) => a.reduce((m, x) => (x === null ? m : m === null || x < m ? x : m), null))

  varias('regexp_replace', (v, p, r, m) => {
    if (v === null || p === null || r === null) return null
    const por = String(r).replaceAll('$', '$$$$').replace(/\\(\d)/g, '$$$1').replaceAll('\\&', '$$&')
    return String(v).replace(regular(p, (m ?? '').replace(/[^gi]/g, '')), por)
  })
  const coincide = (v, p, marcas, niega) =>
    v === null || p === null ? null : regular(p, marcas).test(String(v)) !== niega ? 1 : 0
  fija('pg_regex', (v, p) => coincide(v, p, '', false))
  fija('pg_regex_i', (v, p) => coincide(v, p, 'i', false))
  fija('pg_no_regex', (v, p) => coincide(v, p, '', true))
  fija('pg_no_regex_i', (v, p) => coincide(v, p, 'i', true))
  fija('pg_regexp_matches', (v, p) => {
    if (v === null || p === null) return '[]'
    return JSON.stringify([...String(v).matchAll(regular(p, 'g'))].map((m) => m[1] ?? m[0]))
  })
  varias('pg_substring', (v, a, b) => {
    if (v === null || a === null) return null
    if (typeof a === 'string') {
      const m = regular(a, '').exec(String(v))
      return m ? (m[1] ?? m[0]) : null
    }
    const s = String(v)
    const ini = Number(a) - 1
    return b === undefined ? s.slice(Math.max(ini, 0)) : s.slice(Math.max(ini, 0), Math.max(ini + Number(b), 0))
  })
  fija('split_part', (v, s, n) => (v === null ? null : (String(v).split(s)[Number(n) - 1] ?? '')))
  fija('reverse', (v) => (v === null ? null : [...String(v)].reverse().join('')))
  fija('translate', (v, de, a) => {
    if (v === null) return null
    const [d, h] = [[...de], [...a]]
    return [...String(v)].map((c) => { const i = d.indexOf(c); return i < 0 ? c : (h[i] ?? '') }).join('')
  })
  fija('pg_left', (v, n) => (v === null ? null : String(v).slice(0, Number(n))))
  fija('pg_right', (v, n) => (v === null ? null : Number(n) === 0 ? '' : String(v).slice(-Number(n))))
  varias('btrim', (v, c) => {
    if (v === null) return null
    if (c === undefined) return String(v).replace(/^ +| +$/g, '')
    const s = new Set([...c])
    const t = [...String(v)]
    while (t.length && s.has(t[0])) t.shift()
    while (t.length && s.has(t[t.length - 1])) t.pop()
    return t.join('')
  })
  fija('similarity', (a, b) => {
    if (a === null || b === null) return null
    const [x, y] = [trigramas(a), trigramas(b)]
    const comunes = [...x].filter((t) => y.has(t)).length
    return comunes / (x.size + y.size - comunes || 1)
  })

  // Listas (text[] de PostgreSQL), guardadas como JSON.
  fija('cardinality', (l) => lista(l)?.length ?? null)
  varias('array_length', (l) => lista(l)?.length || null)
  fija('array_remove', (l, x) => { const a = lista(l); return a && JSON.stringify(a.filter((y) => y !== x)) })
  fija('array_append', (l, x) => JSON.stringify([...(lista(l) ?? []), x]))
  fija('array_cat', (a, b) => (a === null && b === null ? null : JSON.stringify([...(lista(a) ?? []), ...(lista(b) ?? [])])))
  varias('array_to_string', (l, s) => { const a = lista(l); return a && a.filter((x) => x !== null).join(s) })
  fija('pg_solapan', (a, b) => { const [x, y] = [lista(a), lista(b)]; return x && y ? (x.some((v) => y.includes(v)) ? 1 : 0) : null })
  const contiene = (a, b) => {
    if (a === null || b === null) return null
    try { return contieneJson(JSON.parse(a), JSON.parse(b)) ? 1 : 0 } catch { return 0 }
  }
  fija('pg_contiene', (a, b) => contiene(a, b))
  fija('pg_contenido', (a, b) => contiene(b, a))
  fija('pg_json_ruta', (v, c) => { const x = ruta(v, c); return x === undefined ? null : JSON.stringify(x) })
  fija('pg_json_ruta_texto', (v, c) => {
    const x = ruta(v, c)
    return x === undefined || x === null ? null : typeof x === 'object' ? JSON.stringify(x) : String(x)
  })
  fija('jsonb_typeof', (v) => {
    if (v === null) return null
    const x = JSON.parse(v)
    return x === null ? 'null' : Array.isArray(x) ? 'array' : typeof x
  })
}
FIN_FUNCIONES_MJS
  cat > "$1/traductor.mjs" <<'FIN_TRADUCTOR_MJS' || return 1
/**
 * Traduce a SQLite el SQL que Torqvoice (y Prisma) escriben para PostgreSQL.
 *
 * Adaptación local de Torqvoice; no es parte del programa original.
 * El código oficial queda igual: solo cambia el adaptador que abre la base.
 */

// ---------------------------------------------------------------- lectura ---

const OPERADORES = [
  '->>', '#>>', '!~*', '::', '->', '#>', '||', '&&', '@>', '<@', '<>', '<=', '>=', '!=', '!~', '~*',
]

function leer(sql) {
  const fichas = []
  let i = 0
  let espacio = ''
  const poner = (tipo, texto) => {
    fichas.push({ tipo, texto, antes: espacio })
    espacio = ''
  }
  while (i < sql.length) {
    const c = sql[i]
    if (/\s/.test(c)) {
      espacio = ' '
      i++
      continue
    }
    if (c === '-' && sql[i + 1] === '-') {
      while (i < sql.length && sql[i] !== '\n') i++
      espacio = ' '
      continue
    }
    if (c === '/' && sql[i + 1] === '*') {
      const fin = sql.indexOf('*/', i + 2)
      i = fin < 0 ? sql.length : fin + 2
      espacio = ' '
      continue
    }
    if (c === "'" || ((c === 'E' || c === 'e') && sql[i + 1] === "'")) {
      const conEscape = c !== "'"
      let j = i + (conEscape ? 2 : 1)
      let valor = ''
      while (j < sql.length) {
        if (sql[j] === "'" && sql[j + 1] === "'") {
          valor += "''"
          j += 2
          continue
        }
        if (conEscape && sql[j] === '\\') {
          const mapa = { n: '\n', t: '\t', r: '\r', "'": "''" }
          valor += mapa[sql[j + 1]] ?? sql[j + 1]
          j += 2
          continue
        }
        if (sql[j] === "'") break
        valor += sql[j++]
      }
      poner('texto', `'${valor}'`)
      i = j + 1
      continue
    }
    if (c === '"') {
      let j = i + 1
      while (j < sql.length) {
        if (sql[j] === '"' && sql[j + 1] === '"') j += 2
        else if (sql[j] === '"') break
        else j++
      }
      poner('nombre', sql.slice(i, j + 1))
      i = j + 1
      continue
    }
    if (c === '$' && /[0-9]/.test(sql[i + 1] ?? '')) {
      const m = /^\$([0-9]+)/.exec(sql.slice(i, i + 12))
      poner('param', `?${m[1]}`)
      i += m[0].length
      continue
    }
    if (/[0-9]/.test(c)) {
      const m = /^[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?/.exec(sql.slice(i, i + 60))
      poner('numero', m[0])
      i += m[0].length
      continue
    }
    if (/[A-Za-z_\u0080-\uffff]/.test(c)) {
      let j = i + 1
      while (j < sql.length && /[A-Za-z0-9_$\u0080-\uffff]/.test(sql[j])) j++
      poner('palabra', sql.slice(i, j))
      i = j
      continue
    }
    const op = OPERADORES.find((o) => sql.startsWith(o, i))
    poner('signo', op ?? c)
    i += (op ?? c).length
  }
  return fichas
}

/** Agrupa paréntesis y corchetes en nodos { tipo:'grupo', abre, hijos }. */
function agrupar(fichas) {
  const pila = [{ hijos: [] }]
  for (const f of fichas) {
    if (f.tipo === 'signo' && (f.texto === '(' || f.texto === '[')) {
      pila.push({ tipo: 'grupo', abre: f.texto, antes: f.antes, hijos: [] })
    } else if (f.tipo === 'signo' && (f.texto === ')' || f.texto === ']')) {
      const g = pila.pop()
      if (!pila.length) throw new Error('SQL con paréntesis sin abrir')
      pila[pila.length - 1].hijos.push(g)
    } else {
      pila[pila.length - 1].hijos.push(f)
    }
  }
  if (pila.length !== 1) throw new Error('SQL con paréntesis sin cerrar')
  return pila[0].hijos
}

function escribir(nodos) {
  let s = ''
  for (const n of nodos) {
    let t
    if (n.tipo === 'grupo') t = (n.abre === '(' ? '(' : '[') + escribir(n.hijos).trim() + (n.abre === '(' ? ')' : ']')
    else if (n.tipo === 'pieza') t = escribir(n.hijos).trim()
    else t = n.texto
    s += (n.antes ?? '') + t
  }
  return s
}

// ------------------------------------------------------------- constructores

const pal = (texto) => ({ tipo: 'palabra', texto, antes: ' ' })
const sig = (texto, antes = '') => ({ tipo: 'signo', texto, antes })
const num = (texto) => ({ tipo: 'numero', texto, antes: ' ' })
const grupo = (hijos, antes = '') => ({ tipo: 'grupo', abre: '(', antes, hijos })
const pieza = (hijos, antes = ' ') => ({ tipo: 'pieza', antes, hijos })
const llamar = (nombre, ...args) =>
  pieza([
    { tipo: 'palabra', texto: nombre, antes: '' },
    grupo(args.flatMap((a, i) => (i ? [sig(','), ...a] : a))),
  ])

const es = (n, ...textos) => n?.tipo === 'palabra' && textos.includes(n.texto.toUpperCase())
const esSigno = (n, ...textos) => n?.tipo === 'signo' && textos.includes(n.texto)
const esGrupo = (n, abre = '(') => n?.tipo === 'grupo' && n.abre === abre
const sinComillas = (n) => (n.tipo === 'nombre' ? n.texto.slice(1, -1).replaceAll('""', '"') : n.texto)

const CLAVES = new Set(
  `SELECT FROM WHERE AND OR NOT IN IS NULL AS ON BY ORDER GROUP HAVING LIMIT OFFSET CASE WHEN THEN ELSE END JOIN LEFT
   RIGHT INNER OUTER FULL CROSS UNION ALL EXCEPT INTERSECT DISTINCT SET VALUES INTO UPDATE INSERT DELETE RETURNING
   LIKE ILIKE BETWEEN EXISTS ASC DESC NULLS FIRST LAST USING WITH ANY SOME FILTER OVER DO NOTHING CONFLICT`.split(/\s+/)
)
const esClave = (n) => n?.tipo === 'palabra' && CLAVES.has(n.texto.toUpperCase())

/** Índice donde empieza el operando que termina en `fin` (inclusive). */
function inicioOperando(l, fin) {
  if (!l[fin]) throw new Error('SQL incompleto: falta un valor antes del operador')
  let i = fin
  if (esGrupo(l[i], '[')) {
    // ARRAY[...] o columna[1]
    i--
    if (es(l[i], 'ARRAY')) return i
  }
  if (esGrupo(l[i])) {
    const previo = l[i - 1]
    if (es(previo, 'FILTER', 'OVER')) return inicioOperando(l, i - 2)
    if (previo && (previo.tipo === 'nombre' || (previo.tipo === 'palabra' && (!esClave(previo) || es(previo, 'LEFT', 'RIGHT'))))) i--
    else return i
  } else if (es(l[i], 'END')) {
    let nivel = 0
    for (; i >= 0; i--) {
      if (es(l[i], 'END')) nivel++
      else if (es(l[i], 'CASE') && --nivel === 0) return i
    }
    return 0
  }
  while (i >= 2 && esSigno(l[i - 1], '.')) i -= 2
  return i
}

/** Índice (inclusive) donde termina el operando que empieza en `ini`. */
function finOperando(l, ini) {
  if (!l[ini]) throw new Error('SQL incompleto: falta un valor después del operador')
  let i = ini
  if (esSigno(l[i], '-', '+')) i++
  if (es(l[i], 'ARRAY') && esGrupo(l[i + 1], '[')) return i + 1
  if (es(l[i], 'CASE')) {
    let nivel = 0
    for (; i < l.length; i++) {
      if (es(l[i], 'CASE')) nivel++
      else if (es(l[i], 'END') && --nivel === 0) return i
    }
    return l.length - 1
  }
  while (esSigno(l[i + 1], '.')) i += 2
  if ((l[i]?.tipo === 'palabra' || l[i]?.tipo === 'nombre') && esGrupo(l[i + 1])) i++
  if (es(l[i + 1], 'FILTER') && esGrupo(l[i + 2])) i += 2
  return i
}

const reemplazar = (l, desde, hasta, ...nuevos) => l.splice(desde, hasta - desde + 1, ...nuevos)

/** Parte una lista por comas de primer nivel. */
function porComas(l) {
  const partes = [[]]
  for (const n of l) {
    if (esSigno(n, ',')) partes.push([])
    else partes[partes.length - 1].push(n)
  }
  return partes
}

const unir = (partes) => partes.flatMap((p, i) => (i ? [sig(','), ...p] : p))

const esUtc = (n) => n?.tipo === 'texto' && /^'(utc|gmt|etc\/utc)'$/i.test(n.texto)

// ------------------------------------------------------------ conversiones ---

const ENTEROS = new Set(['INT', 'INTEGER', 'INT2', 'INT4', 'INT8', 'BIGINT', 'SMALLINT'])
const REALES = new Set(['FLOAT', 'FLOAT4', 'FLOAT8', 'REAL', 'DOUBLE'])
const DECIMALES = new Set(['NUMERIC', 'DECIMAL', 'MONEY'])
const TEXTOS = new Set(['TEXT', 'VARCHAR', 'CHAR', 'BPCHAR', 'CHARACTER', 'CITEXT', 'UUID', 'NAME'])
const FECHAS_HORA = new Set(['TIMESTAMP', 'TIMESTAMPTZ'])

/** Lee un nombre de tipo desde `i`. Devuelve { nombre, arreglo, fin }. */
function leerTipo(l, i) {
  if (l[i]?.tipo !== 'palabra' && l[i]?.tipo !== 'nombre') return null
  let fin = i
  while (esSigno(l[fin + 1], '.')) fin += 2
  const nombre = sinComillas(l[fin]).toUpperCase()
  if (nombre === 'DOUBLE' && es(l[fin + 1], 'PRECISION')) fin++
  if (nombre === 'CHARACTER' && es(l[fin + 1], 'VARYING')) fin++
  if (esGrupo(l[fin + 1]) && nombre !== 'TEXT') fin++
  if (es(l[fin + 1], 'WITH', 'WITHOUT') && es(l[fin + 2], 'TIME') && es(l[fin + 3], 'ZONE')) fin += 3
  let arreglo = false
  while (esGrupo(l[fin + 1], '[') && l[fin + 1].hijos.length === 0) {
    fin++
    arreglo = true
  }
  return { nombre, arreglo, fin }
}

function convertir(operando, tipo) {
  // Lo que queda envuelto ya no lo ven los pasos siguientes: se resuelve aquí.
  funciones(operando)
  if (tipo.arreglo) return pieza(operando)
  const como = (t) =>
    pieza([{ tipo: 'palabra', texto: 'CAST', antes: '' }, grupo([...operando, pal('AS'), pal(t)])])
  if (ENTEROS.has(tipo.nombre)) return como('INTEGER')
  if (REALES.has(tipo.nombre)) return como('REAL')
  if (DECIMALES.has(tipo.nombre)) return como('NUMERIC')
  if (TEXTOS.has(tipo.nombre)) return como('TEXT')
  if (FECHAS_HORA.has(tipo.nombre)) return llamar('pg_ts', operando)
  if (tipo.nombre === 'DATE') return llamar('pg_date', operando)
  // boolean, json, jsonb, enumerados: en SQLite el valor ya sirve como está.
  return pieza(operando)
}

const FUNCIONES = {
  NOW: 'pg_now',
  TRANSACTION_TIMESTAMP: 'pg_now',
  CLOCK_TIMESTAMP: 'pg_now',
  ROUND: 'pg_round',
  LEFT: 'pg_left',
  RIGHT: 'pg_right',
  DATE_TRUNC: 'pg_date_trunc',
  ARRAY_AGG: 'json_group_array',
  JSON_AGG: 'json_group_array',
  JSONB_AGG: 'json_group_array',
  JSON_BUILD_OBJECT: 'json_object',
  JSONB_BUILD_OBJECT: 'json_object',
  JSONB_ARRAY_LENGTH: 'json_array_length',
  BOOL_OR: 'max',
  BOOL_AND: 'min',
  CHAR_LENGTH: 'length',
}

// ------------------------------------------------------------- traducción ---

/** Reemplaza en todo el árbol `alias.columna` por `alias.value`. */
function renombrarColumna(l, alias, columna) {
  for (let i = 0; i < l.length; i++) {
    if (l[i].hijos) renombrarColumna(l[i].hijos, alias, columna)
    if (
      esSigno(l[i + 1], '.') &&
      l[i].tipo !== 'signo' && !l[i].hijos &&
      sinComillas(l[i]).toLowerCase() === alias &&
      l[i + 2] && !l[i + 2].hijos &&
      sinComillas(l[i + 2]).toLowerCase() === columna
    ) {
      l[i + 2] = { tipo: 'palabra', texto: 'value', antes: '' }
    }
  }
}

function renombrarIndice(l, alias) {
  for (let i = 0; i < l.length; i++) {
    if (l[i].hijos) renombrarIndice(l[i].hijos, alias)
    if (l[i].tipo === 'palabra' && l[i].texto.toLowerCase() === alias && esGrupo(l[i + 1], '[')) {
      reemplazar(l, i + 1, i + 1, sig('.'), { tipo: 'palabra', texto: 'value', antes: '' })
    }
  }
}

/** `func(...) AS alias(col)` o `func(...) AS alias`. */
function leerAlias(l, i) {
  let j = i
  if (es(l[j], 'AS')) j++
  if (!l[j] || l[j].hijos || l[j].tipo === 'signo' || esClave(l[j])) return null
  const alias = sinComillas(l[j]).toLowerCase()
  if (esGrupo(l[j + 1])) return { alias, columnas: porComas(l[j + 1].hijos).map((p) => sinComillas(p[0])), fin: j + 1, nodo: l[j] }
  return { alias, columnas: null, fin: j, nodo: l[j] }
}

const FIN_ORDEN = ['LIMIT', 'OFFSET', 'FOR', 'UNION', 'EXCEPT', 'INTERSECT', 'RETURNING', 'ROWS', 'RANGE', 'FETCH']

function traducirLista(l, contexto) {
  // Se resuelve primero lo que mira hacia los hijos sin traducir.
  arreglosEnFrom(l)
  for (const n of l) if (n.hijos) traducirLista(n.hijos, contexto)

  const ctx = { ...contexto, compuesto: l.some((n) => es(n, 'UNION', 'EXCEPT', 'INTERSECT')) }
  esquemas(l)
  bloqueos(l)
  conversiones(l)
  zonas(l)
  funciones(l)
  operadores(l, ctx)
  distintoPor(l)
  ordenes(l, ctx)
  limites(l)
}

function arreglosEnFrom(l) {
  for (let i = 0; i < l.length; i++) {
    if (es(l[i], 'UNNEST') && esGrupo(l[i + 1])) {
      const arg = l[i + 1].hijos
      // SELECT unnest(x) AS s   (sin FROM)
      if (es(l[i - 1], 'SELECT') && !l.some((n) => es(n, 'FROM'))) {
        const resto = l.slice(i + 2)
        reemplazar(l, i, l.length - 1, pal('value'), ...resto, pal('FROM'), pal('json_each'), grupo(arg))
        continue
      }
      const a = leerAlias(l, i + 2)
      l[i] = { ...l[i], texto: 'json_each' }
      if (a?.columnas) {
        reemplazar(l, a.fin, a.fin)
        renombrarColumna(l, a.alias, a.columnas[0].toLowerCase())
      } else if (a) {
        renombrarColumna(l, a.alias, a.alias)
      }
    }
    if (es(l[i], 'REGEXP_MATCHES') && esGrupo(l[i + 1])) {
      const a = leerAlias(l, i + 2)
      const args = porComas(l[i + 1].hijos)
      l[i] = { ...l[i], texto: 'json_each' }
      l[i + 1] = grupo([llamar('pg_regexp_matches', args[0], args[1])])
      if (a) renombrarIndice(l, a.alias)
    }
  }
}

function esquemas(l) {
  for (let i = 0; i < l.length - 1; i++) {
    if (!esSigno(l[i + 1], '.') || l[i].hijos || l[i].tipo === 'signo') continue
    if (esSigno(l[i - 1], '.')) continue
    const n = sinComillas(l[i])
    if (n === 'public') l[i] = { tipo: 'palabra', texto: 'main', antes: l[i].antes }
    else if (n === 'pg_temp') l[i] = { tipo: 'palabra', texto: 'temp', antes: l[i].antes }
    else if (n === 'pg_catalog') reemplazar(l, i, i + 1)
  }
}

/** SQLite bloquea la base completa al escribir: FOR UPDATE y parecidos sobran. */
function bloqueos(l) {
  for (let i = 0; i < l.length; i++) {
    if (!es(l[i], 'FOR')) continue
    let j = i + 1
    if (es(l[j], 'NO') && es(l[j + 1], 'KEY')) j += 2
    else if (es(l[j], 'KEY')) j++
    if (!es(l[j], 'UPDATE', 'SHARE')) continue
    if (es(l[j + 1], 'OF')) {
      j += 2
      while (esSigno(l[j + 1], ',', '.')) j += 2
    }
    if (es(l[j + 1], 'NOWAIT')) j++
    else if (es(l[j + 1], 'SKIP') && es(l[j + 2], 'LOCKED')) j += 2
    reemplazar(l, i, j)
    i--
  }
}

function conversiones(l) {
  for (let i = 0; i < l.length; i++) {
    if (esSigno(l[i], '::')) {
      const tipo = leerTipo(l, i + 1)
      if (!tipo) throw new Error('Conversión de tipo no reconocida')
      const ini = inicioOperando(l, i - 1)
      const operando = l.slice(ini, i)
      const antes = operando[0]?.antes ?? ' '
      const nuevo = convertir(operando, tipo)
      nuevo.antes = antes
      reemplazar(l, ini, tipo.fin, nuevo)
      i = ini
    } else if (es(l[i], 'CAST') && esGrupo(l[i + 1])) {
      const h = l[i + 1].hijos
      const k = h.findLastIndex((n) => es(n, 'AS'))
      const tipo = k > 0 ? leerTipo(h, k + 1) : null
      if (tipo) {
        const nuevo = convertir(h.slice(0, k), tipo)
        nuevo.antes = l[i].antes
        reemplazar(l, i, i + 1, nuevo)
      }
    }
  }
}

function zonas(l) {
  for (let i = 0; i < l.length; i++) {
    if (!(es(l[i], 'AT') && es(l[i + 1], 'TIME') && es(l[i + 2], 'ZONE'))) continue
    const ini = inicioOperando(l, i - 1)
    const fin = finOperando(l, i + 3)
    const operando = l.slice(ini, i)
    const zona = l.slice(i + 3, fin + 1)
    const antes = operando[0]?.antes ?? ' '
    funciones(operando)
    // Las fechas se guardan en UTC: pasar a UTC, o declararlas UTC, no las cambia.
    const nuevo = zona.length === 1 && esUtc(zona[0]) ? pieza(operando) : llamar('pg_tz', operando, zona)
    nuevo.antes = antes
    reemplazar(l, ini, fin, nuevo)
    i = ini
  }
}

function funciones(l) {
  for (let i = 0; i < l.length; i++) {
    const n = l[i]
    if (n.tipo !== 'palabra' || esSigno(l[i - 1], '.')) continue
    const g = l[i + 1]
    if (es(n, 'INTERVAL') && g?.tipo === 'texto') {
      const signo = l[i - 1]
      if (esSigno(signo, '+', '-')) {
        const ini = inicioOperando(l, i - 2)
        const fecha = l.slice(ini, i - 1)
        const op = { tipo: 'texto', texto: `'${signo.texto}'`, antes: '' }
        reemplazar(l, ini, i + 1, llamar('pg_intervalo', fecha, [op], [g]))
        i = ini
      }
      continue
    }
    if (es(n, 'CURRENT_TIMESTAMP', 'LOCALTIMESTAMP') && !esGrupo(g)) {
      l[i] = llamar('pg_now')
      continue
    }
    if (es(n, 'ILIKE')) {
      l[i] = { ...n, texto: 'LIKE' }
      continue
    }
    if (es(n, 'ARRAY') && esGrupo(g, '[')) {
      reemplazar(l, i, i + 1, llamar('json_array', g.hijos))
      continue
    }
    if (!esGrupo(g)) continue
    const mayus = n.texto.toUpperCase()
    if (mayus === 'EXTRACT') {
      const k = g.hijos.findIndex((x) => es(x, 'FROM'))
      const campo = { tipo: 'texto', texto: `'${g.hijos[0].texto.toLowerCase()}'`, antes: '' }
      reemplazar(l, i, i + 1, llamar('pg_extract', [campo], g.hijos.slice(k + 1)))
    } else if (mayus === 'SUBSTRING') {
      const k = g.hijos.findIndex((x) => es(x, 'FROM'))
      const args = k > 0
        ? [g.hijos.slice(0, k), ...porCorte(g.hijos.slice(k + 1), 'FOR')]
        : porComas(g.hijos)
      reemplazar(l, i, i + 1, llamar('pg_substring', ...args))
    } else if (mayus === 'ANY' || mayus === 'SOME' || mayus === 'ALL') {
      if (g.hijos.some((x) => es(x, 'SELECT'))) continue
      const op = l[i - 1]
      const dentro = grupo([pal('SELECT'), pal('value'), pal('FROM'), pal('json_each'), grupo(g.hijos)], ' ')
      if (mayus !== 'ALL' && esSigno(op, '=')) reemplazar(l, i - 1, i + 1, pal('IN'), dentro)
      else if (mayus === 'ALL' && esSigno(op, '<>', '!=')) reemplazar(l, i - 1, i + 1, pal('NOT'), pal('IN'), dentro)
      else if (es(op, 'LIKE', 'ILIKE')) {
        const ini = inicioOperando(l, i - 2)
        const izq = l.slice(ini, i - 1)
        reemplazar(l, ini, i + 1, llamar(mayus === 'ALL' ? 'pg_like_all' : 'pg_like_any', izq, g.hijos))
        i = ini
      }
    } else if ((mayus === 'LEFT' || mayus === 'RIGHT') && porComas(g.hijos).length !== 2) {
      // LEFT JOIN (...) no es la función
    } else if (Object.hasOwn(FUNCIONES, mayus)) {
      l[i] = { ...n, texto: FUNCIONES[mayus] }
    }
  }
}

function porCorte(l, palabra) {
  const k = l.findIndex((x) => es(x, palabra))
  return k < 0 ? [l] : [l.slice(0, k), l.slice(k + 1)]
}

const FUNCION_DE_OPERADOR = {
  '&&': 'pg_solapan',
  '@>': 'pg_contiene',
  '<@': 'pg_contenido',
  '#>': 'pg_json_ruta',
  '#>>': 'pg_json_ruta_texto',
  '~': 'pg_regex',
  '~*': 'pg_regex_i',
  '!~': 'pg_no_regex',
  '!~*': 'pg_no_regex_i',
}

function ultimoNombre(operando) {
  const n = operando[operando.length - 1]
  if (!n) return null
  if (n.tipo === 'nombre') return sinComillas(n)
  if (n.tipo === 'palabra' && !esClave(n)) return n.texto
  return null
}

/**
 * ¿Se compara u ordena este valor como texto en orden alfabético?
 * true: es una columna de texto. false: no lo es. null: no se sabe.
 */
function pideOrdenTexto(operando, ctx) {
  if (operando.length === 1 && operando[0].tipo === 'numero') return false
  const nombre = ultimoNombre(operando)
  if (nombre === null) return null
  if (/^id$|Id$|_id$/.test(nombre)) return false
  if (ctx.columnas?.texto.has(nombre)) return true
  if (ctx.columnas?.todas.has(nombre)) return false
  return null
}

function operadores(l, ctx) {
  // lista || lista (así agrega Prisma a una columna text[]).
  for (let i = 1; i < l.length - 1; i++) {
    if (!esSigno(l[i], '||')) continue
    const ini = inicioOperando(l, i - 1)
    const fin = finOperando(l, i + 1)
    const [izq, der] = [l.slice(ini, i), l.slice(i + 1, fin + 1)]
    if (!ctx.columnas?.listas?.has(ultimoNombre(izq)) && !ctx.columnas?.listas?.has(ultimoNombre(der))) continue
    reemplazar(l, ini, fin, llamar('array_cat', izq, der))
    i = ini
  }
  for (const orden of [['#>', '#>>'], ['&&', '@>', '<@', '~', '~*', '!~', '!~*']]) {
    for (let i = 0; i < l.length; i++) {
      if (!esSigno(l[i], ...orden)) continue
      const ini = inicioOperando(l, i - 1)
      const fin = finOperando(l, i + 1)
      const nuevo = llamar(FUNCION_DE_OPERADOR[l[i].texto], l.slice(ini, i), l.slice(i + 1, fin + 1))
      reemplazar(l, ini, fin, nuevo)
      i = ini
    }
  }
  // Mayor y menor entre textos siguen el mismo orden que ORDER BY; si no, las
  // listas que cargan por tramos se saltarían filas. A los números no les afecta.
  for (let i = 1; i < l.length - 1; i++) {
    if (!esSigno(l[i], '<', '>', '<=', '>=')) continue
    const ini = inicioOperando(l, i - 1)
    const fin = finOperando(l, i + 1)
    const izq = l.slice(ini, i)
    const der = l.slice(i + 1, fin + 1)
    if (izq.length === 1 && esGrupo(izq[0]) && izq[0].hijos.some((n) => esSigno(n, ','))) continue
    if (pideOrdenTexto(izq, ctx) === false || pideOrdenTexto(der, ctx) === false) continue
    const signo = l[i]
    reemplazar(l, ini, fin, llamar('pg_orden', izq), { ...signo, antes: ' ' }, llamar('pg_orden', der))
    i = ini + 2
  }
}

function buscarOrden(l, desde) {
  for (let i = desde; i < l.length - 1; i++) if (es(l[i], 'ORDER') && es(l[i + 1], 'BY')) return i
  return -1
}

/** SELECT DISTINCT ON (a) ... ORDER BY a, b  ->  la primera fila de cada grupo. */
function distintoPor(l) {
  for (let i = 0; i < l.length; i++) {
    if (!(es(l[i], 'SELECT') && es(l[i + 1], 'DISTINCT') && es(l[i + 2], 'ON') && esGrupo(l[i + 3]))) continue
    const clave = l[i + 3].hijos
    const cuantas = porComas(clave).length
    let fin = l.findIndex((n, k) => k > i && es(n, 'UNION', 'EXCEPT', 'INTERSECT', 'LIMIT', 'OFFSET'))
    if (fin < 0) fin = l.length
    const k = buscarOrden(l, i + 4)
    const hayOrden = k >= 0 && k < fin
    const resto = hayOrden ? porComas(l.slice(k + 2, fin)).slice(cuantas) : []
    const cuerpo = l.slice(i + 4, hayOrden ? k : fin)
    const ventana = [pal('PARTITION'), pal('BY'), pieza(clave)]
    if (resto.length) ventana.push(pal('ORDER'), pal('BY'), ...unir(resto))
    const nuevo = [
      pal('SELECT'), sig('*', ' '), pal('FROM'),
      grupo([pal('SELECT'), pal('row_number'), grupo([]), pal('OVER'), grupo(ventana, ' '), pal('AS'), pal('__fila'), sig(','), ...cuerpo], ' '),
      pal('WHERE'), pal('__fila'), sig('=', ' '), num('1'),
    ]
    reemplazar(l, i, fin - 1, ...nuevo)
    i += nuevo.length - 1
  }
}

/**
 * PostgreSQL deja los vacíos al final en orden ascendente y ordena los textos
 * sin separar mayúsculas de minúsculas; SQLite hace lo contrario en ambas.
 */
function ordenes(l, ctx) {
  for (let i = buscarOrden(l, 0); i >= 0; i = buscarOrden(l, i + 2)) {
    let fin = l.findIndex((n, k) => k > i + 1 && es(n, ...FIN_ORDEN))
    if (fin < 0) fin = l.length
    const partes = porComas(l.slice(i + 2, fin)).map((p) => {
      let k = p.length
      const nulos = p.findIndex((n) => es(n, 'NULLS'))
      const cola = nulos >= 0 ? p.slice(nulos) : []
      if (nulos >= 0) k = nulos
      let sentido = null
      if (es(p[k - 1], 'ASC', 'DESC')) sentido = p[--k]
      const valor = p.slice(0, k)
      const posicion = valor.length === 1 && valor[0].tipo === 'numero'
      const texto = posicion || ctx.compuesto ? false : pideOrdenTexto(valor, ctx)
      const nombre = ultimoNombre(valor)
      const seguro = nombre !== null && ctx.columnas?.todas.has(nombre) && !ctx.columnas.anulables.has(nombre)
      const salida = texto === false ? valor : [llamar('pg_orden', valor)]
      if (sentido) salida.push(sentido)
      if (cola.length) salida.push(...cola)
      else if (!seguro) salida.push(pal('NULLS'), pal(es(sentido, 'DESC') ? 'FIRST' : 'LAST'))
      return salida
    })
    reemplazar(l, i + 2, fin - 1, ...unir(partes))
  }
}

function limites(l) {
  for (let i = 0; i < l.length; i++) {
    if (es(l[i], 'LIMIT') && es(l[i + 1], 'ALL')) l[i + 1] = sig('-1', ' ')
    if (!es(l[i], 'OFFSET')) continue
    const k = l.findLastIndex((n, j) => j < i && es(n, 'LIMIT', 'SELECT'))
    if (k >= 0 && es(l[k], 'LIMIT')) continue
    // SQLite pide LIMIT para aceptar OFFSET; y LIMIT puede venir después.
    const despues = l.findIndex((n, j) => j > i && es(n, 'LIMIT'))
    if (despues > 0) {
      const limite = l.splice(despues, finOperando(l, despues + 1) - despues + 1)
      l.splice(i, 0, ...limite)
      i += limite.length
    } else {
      l.splice(i, 0, pal('LIMIT'), sig('-1', ' '))
      i += 2
    }
  }
}

/** `FROM (consulta) AS nombre(col)` -> `WITH nombre(col) AS (consulta) ... FROM nombre`. */
function nombresDeColumnas(l) {
  const extraidas = []
  for (let i = 0; i < l.length; i++) {
    if (!esGrupo(l[i]) || !es(l[i].hijos[0], 'SELECT', 'VALUES')) continue
    if (!es(l[i - 1], 'FROM', 'JOIN') && !esSigno(l[i - 1], ',')) continue
    const a = leerAlias(l, i + 1)
    if (!a?.columnas) continue
    extraidas.push([{ ...a.nodo, antes: ' ' }, l[a.fin], pal('AS'), { ...l[i], antes: ' ' }])
    reemplazar(l, i, a.fin, { ...a.nodo, antes: ' ' })
  }
  if (!extraidas.length) return
  if (es(l[0], 'WITH')) l.splice(1, 0, ...unir(extraidas), sig(','))
  else l.unshift(pal('WITH'), ...unir(extraidas))
}

/** VALUES (..., DEFAULT, ...): SQLite no lo acepta; se escribe el valor por defecto de la columna. */
function valoresPorDefecto(l, ctx) {
  const v = l.findIndex((n) => es(n, 'VALUES'))
  if (!es(l[0], 'INSERT') || v < 0) return
  const k = l.findLastIndex((n, j) => j < v && esGrupo(n))
  if (k < 1) return
  const tabla = sinComillas(l[k - 1])
  const nombres = porComas(l[k].hijos).map((p) => sinComillas(p[p.length - 1]))
  for (let i = v + 1; i < l.length && !es(l[i], 'ON', 'RETURNING'); i++) {
    if (!esGrupo(l[i])) continue
    const partes = porComas(l[i].hijos)
    if (!partes.some((p) => p.length === 1 && es(p[0], 'DEFAULT'))) continue
    l[i].hijos = unir(
      partes.map((p, c) =>
        p.length === 1 && es(p[0], 'DEFAULT')
          ? [{ tipo: 'palabra', texto: ctx.valorPorDefecto?.(tabla, nombres[c]) ?? 'NULL', antes: c ? ' ' : '' }]
          : p
      )
    )
  }
}

/** En RETURNING SQLite no acepta main."tabla"."columna": basta la columna. */
function devolucion(l) {
  const r = l.findIndex((n) => es(n, 'RETURNING'))
  if (r < 0) return
  for (let i = r + 1; i < l.length; i++) {
    while (esSigno(l[i + 1], '.') && l[i + 2] && !esSigno(l[i], '.')) {
      const antes = l[i].antes
      l.splice(i, 2)
      l[i] = { ...l[i], antes }
    }
  }
}

/**
 * Traduce una instrucción completa.
 * Devuelve { orden, sql, lectura }: `orden` dice qué hacer cuando no es SQL corriente.
 */
export function traducir(sql, contexto = {}) {
  const limpio = sql.trim().replace(/;\s*$/, '')
  const cabeza = limpio.slice(0, 200).replace(/\s+/g, ' ').toUpperCase()

  if (/^SET TRANSACTION READ ONLY/.test(cabeza)) return { orden: 'solo-lectura', sql: '' }
  if (/^(SET|RESET) /.test(cabeza)) return { orden: 'nada', sql: '' }
  if (/^DISCARD TEMP/.test(cabeza)) return { orden: 'borrar-vistas', sql: '' }
  if (/^BEGIN\b|^START TRANSACTION/.test(cabeza)) return { orden: 'begin', sql: 'BEGIN IMMEDIATE' }
  if (/^COMMIT\b/.test(cabeza)) return { orden: 'commit', sql: 'COMMIT' }
  if (/^ROLLBACK$/.test(cabeza)) return { orden: 'rollback', sql: 'ROLLBACK' }
  if (/^SELECT PG_(TRY_)?ADVISORY_(XACT_)?(UN)?LOCK/.test(cabeza)) return { orden: 'sql', sql: 'SELECT 1', lectura: true }

  // El número más alto, de cualquier largo: el NUMERIC de SQLite pierde cifras.
  const l = agrupar(leer(limpio.replace(/\bMAX\(\s*CAST\(\s*(substring\([^()]*\))\s+AS\s+NUMERIC\s*\)\s*\)::text/gi, 'pg_max_entero($1)')))
  let orden = 'sql'
  let vista = null

  if (es(l[0], 'CREATE') && es(l[1], 'OR') && es(l[2], 'REPLACE') && es(l[3], 'TEMPORARY', 'TEMP') && es(l[4], 'VIEW')) {
    vista = sinComillas(l[5])
    orden = 'vista'
    l.splice(1, 2)
  }

  traducirLista(l, contexto)
  nombresDeColumnas(l)
  valoresPorDefecto(l, contexto)
  devolucion(l)

  const lectura = es(l[0], 'SELECT', 'VALUES') || (es(l[0], 'WITH') && !l.some((n) => es(n, 'INSERT', 'UPDATE', 'DELETE')))
  return { orden, sql: escribir(l).trim(), vista, lectura }
}

export const interno = { leer, agrupar, escribir, porComas, es, esSigno, esGrupo, sinComillas }
FIN_TRADUCTOR_MJS
}

opcion(){ printf '%s\n' "${WHITE}$1)${NC} $3$2${NC}"; }
while true; do
  header
  opcion 1  "Instalar TorqVoice (Docker o normal, SQLite o PostgreSQL)" "$YELLOW"
  opcion 2  "Verificar dependencias" "$CYAN"
  opcion 3  "Estado" "$GREEN"
  opcion 4  "Reiniciar" "$GREEN"
  opcion 5  "Ver logs" "$GREEN"
  opcion 6  "Mostrar URL" "$GREEN"
  opcion 7  "Actualizar" "$GREEN"
  opcion 8  "Desinstalar" "$CYAN"
  opcion 9  "Cambiar URL" "$YELLOW"
  opcion 10 "Editar .env de TorqVoice (URL / IP) Acceso" "$YELLOW"
  opcion 11 "Crear respaldo" "$GREEN"
  opcion 12 "Restaurar respaldo" "$YELLOW"
  echo
  opcion 0  "Salir" "$CYAN"
  echo
  read -rp "Opción: " OP || exit 0
  case "$OP" in
    1)  instalar_torqvoice; pausa ;;
    2)  verificar_dependencias; pausa ;;
    3)  estado_torqvoice; pausa ;;
    4)  reiniciar_torqvoice; pausa ;;
    5)  ver_logs; pausa ;;
    6)  mostrar_url; pausa ;;
    7)  actualizar_torqvoice; pausa ;;
    8)  desinstalar_torqvoice; pausa ;;
    9)  cambiar_url; pausa ;;
    10) editar_env_torqvoice; pausa ;;
    11) respaldar_torqvoice; pausa ;;
    12) restaurar_torqvoice; pausa ;;
    0)  exit 0 ;;
  esac
done
