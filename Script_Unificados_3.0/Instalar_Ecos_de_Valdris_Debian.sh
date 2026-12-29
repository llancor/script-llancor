#!/usr/bin/env bash
# ===========================================================================
# Ecos de Valdris - Instalador para Debian y Ubuntu (normal o con Docker)
# ---------------------------------------------------------------------------
#   sudo bash Instalar_Ecos_de_Valdris_Debian.sh
#
# Un solo menú con las mismas opciones para las dos formas de instalar:
#   1) Normal: Node.js + servicio de systemd      /opt/ecos-valdris
#   2) Docker: contenedor + docker compose        /opt/ecos-valdris-docker
# En ambas, web/ es el juego con su servidor, datos/ son las cuentas y ecos.env la configuración.
#
# El juego se toma de esta misma carpeta (el paquete descomprimido o un .zip) o de GitHub, con
# usuario y token. Al actualizar se guarda un respaldo, las cuentas se conservan y, si la versión
# nueva no arranca, se vuelve sola a la anterior.
#
# Variables opcionales (con «sudo -E»): ECOS_DIR, ECOS_DIR_DOCKER, ECOS_RESPALDOS,
# ECOS_RESPALDOS_DOCKER, ECOS_REPO_URL, ECOS_REPO_RAMA, ECOS_REPO_CARPETA, ECOS_NODE.
# ===========================================================================
set -uo pipefail

VERSION_INSTALADOR='1.0.0'
PUERTO_DEFECTO=8123
NODE_VERSION="${ECOS_NODE:-26}"
REPO_URL="${ECOS_REPO_URL:-https://github.com/llancor/seshat.git}"
REPO_RAMA="${ECOS_REPO_RAMA:-main}"
REPO_CARPETA="${ECOS_REPO_CARPETA:-Ecos_de_Valdris}"
SERVICIO='ecos-valdris'
UNIDAD="/etc/systemd/system/$SERVICIO.service"
USUARIO='ecos-valdris'
UID_DOCKER=10001
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Apariencia y utilidades -------------------------------------------------
if [[ -t 1 ]]; then
  C_CIAN=$'\e[1;36m'; C_AMAR=$'\e[1;33m'; C_VERDE=$'\e[1;32m'; C_ROJO=$'\e[1;31m'; C_GRIS=$'\e[0;37m'; C_FIN=$'\e[0m'
else
  C_CIAN=''; C_AMAR=''; C_VERDE=''; C_ROJO=''; C_GRIS=''; C_FIN=''
fi
info(){  printf '%s\n' "${C_CIAN}==>${C_FIN} $*" >&2; }
ok(){    printf '%s\n' "${C_VERDE}OK${C_FIN}  $*" >&2; }
aviso(){ printf '%s\n' "${C_AMAR}!!${C_FIN}  $*" >&2; }
fail(){  printf '%s\n' "${C_ROJO}ERROR${C_FIN} $*" >&2; }
limpiar(){ if [[ -t 1 ]]; then clear 2>/dev/null || true; fi; }
opcion_menu(){ printf '  %s%2s)%s %s\n' "$C_AMAR" "$1" "$C_FIN" "$2"; }

# Debe correr como root: escribe en /opt y crea el servicio. Si no, se relanza con sudo.
if [[ $EUID -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then exec sudo -E bash "${BASH_SOURCE[0]}" "$@"; fi
  fail 'Ejecuta este instalador como root:  su -c "bash Instalar_Ecos_de_Valdris_Debian.sh"'
  exit 1
fi

# Las respuestas se leen del terminal aunque la entrada estándar esté ocupada.
if { exec 3</dev/tty; } 2>/dev/null; then :; else exec 3<&0; fi
preguntar(){ local r=''; printf '%s' "$1" >&2; IFS= read -r r <&3 || true; printf '%s' "$r"; }
confirmar(){ [[ "$(preguntar "$1 (s/N): ")" =~ ^([sS]|[sS][iIíÍ])$ ]]; }
pausa(){ preguntar 'Presiona Enter para volver al menú...' >/dev/null; }

# Temporales: todos en una carpeta privada, que se vacía tras cada opción y se borra al salir.
SESION_TMP="$(mktemp -d /tmp/ecos-valdris.XXXXXX)" || exit 1
chmod 700 "$SESION_TMP"
nuevo_temporal(){ mktemp -d "$SESION_TMP/t.XXXXXX"; }
vaciar_temporales(){ find "$SESION_TMP" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true; }
trap 'rm -rf -- "$SESION_TMP"' EXIT

# --- Las dos formas de instalar ------------------------------------------------
usar(){   # usar normal|docker: todo lo demás trabaja sobre estas variables
  FORMA="$1"
  if [[ "$FORMA" == docker ]]; then
    TITULO='Instalación con Docker'
    RAIZ="${ECOS_DIR_DOCKER:-/opt/ecos-valdris-docker}"
    RESPALDOS="${ECOS_RESPALDOS_DOCKER:-/var/backups/ecos-valdris-docker}"
    PREFIJO='ecos-valdris-docker'
  else
    TITULO='Instalación normal'
    RAIZ="${ECOS_DIR:-/opt/ecos-valdris}"
    RESPALDOS="${ECOS_RESPALDOS:-/var/backups/ecos-valdris}"
    PREFIJO='ecos-valdris'
  fi
  APP="$RAIZ/web"; DATOS="$RAIZ/datos"; CONFIG="$RAIZ/ecos.env"
}

es_programa(){ [[ -f "$1/servidor.mjs" && -f "$1/juego/index.html" && -f "$1/juego/acceso.html" ]]; }
instalado(){ [[ -f "$APP/servidor.mjs" && -f "$CONFIG" ]]; }
exigir_instalado(){ instalado && return 0; aviso "El juego no está instalado de esta forma ($RAIZ)."; return 1; }
version_de(){ local v=''; [[ -f "$1/VERSION" ]] && v="$(tr -cd 'A-Za-z0-9._-' < "$1/VERSION")"; printf '%s' "${v:-desconocida}"; }

leer_conf(){ local v; v="$(sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n1)"; printf '%s' "${v:-${3:-}}"; }
escribir_conf(){   # escribir_conf CLAVE VALOR
  local otras=''
  mkdir -p "$RAIZ"
  [[ -f "$CONFIG" ]] && otras="$(grep -v "^$1=" "$CONFIG")"
  { [[ -n "$otras" ]] && printf '%s\n' "$otras"; printf '%s=%s\n' "$1" "$2"; } > "$CONFIG.nuevo" && mv -f "$CONFIG.nuevo" "$CONFIG"
}
puerto_actual(){ leer_conf "$CONFIG" PUERTO "$PUERTO_DEFECTO"; }
# El juego corre sin privilegios, y así no puede usar puertos menores a 1024.
puerto_valido(){ [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 >= 1024 && $1 <= 65535 )); }
puerto_ocupado(){ ss -ltnH "sport = :$1" 2>/dev/null | grep -q .; }
correo_valido(){ [[ "$1" =~ ^[A-Za-z0-9._%+][A-Za-z0-9._%+-]*@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; }

# --- 1) Dependencias ------------------------------------------------------------
# confdef y confold: ante un archivo de configuración modificado, dpkg conserva el actual sin preguntar.
apt_paso(){
  DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Progress-Fancy=0 -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold "$@" </dev/null 2>&1 | sed -u 's/^/    /' >&2
}

instalar_dependencias(){
  local paquetes=(ca-certificates curl git unzip tar xz-utils iproute2)
  info 'Actualizando la lista de paquetes...'
  apt_paso update || aviso 'apt-get update dio errores (¿sin internet, repositorio caído o reloj desfasado? revisa «date»). Se intenta seguir.'
  if [[ "$FORMA" == docker ]]; then
    paquetes+=(apparmor)
    # El Docker de download.docker.com choca con el paquete docker.io: se respeta el que haya.
    command -v docker >/dev/null 2>&1 || paquetes+=(docker.io)
  else
    paquetes+=(libatomic1)
  fi
  info "Instalando: ${paquetes[*]}"
  apt_paso install -y "${paquetes[@]}" || { fail 'No se pudieron instalar las dependencias (ver el detalle arriba).'; return 1; }
  if [[ "$FORMA" == docker ]]; then instalar_docker || return 1; fi
  faltan_dependencias && return 1
  ok 'Dependencias instaladas.'
}

dc(){ ( cd "$RAIZ" 2>/dev/null || exit 1
  if docker compose version >/dev/null 2>&1; then docker compose "$@"; else docker-compose "$@"; fi ); }
docker_disponible(){ command -v docker >/dev/null 2>&1 && { docker compose version >/dev/null 2>&1 || command -v docker-compose >/dev/null 2>&1; }; }

instalar_docker(){
  local p
  systemctl enable --now docker >/dev/null 2>&1 || true
  docker info >/dev/null 2>&1 || { fail 'Docker se instaló, pero no responde. Revisa: systemctl status docker'; return 1; }
  # Compose por apt, del más nuevo al más antiguo.
  for p in docker-compose-v2 docker-compose-plugin docker-compose; do
    docker_disponible && break
    apt-cache show "$p" >/dev/null 2>&1 || continue
    info "Instalando $p..."
    apt_paso install -y "$p" || aviso "No se pudo con $p."
  done
  docker_disponible || descargar_compose
}

# Complemento oficial de docker compose, comprobado con su suma SHA-256.
descargar_compose(){
  local arq url tmp esperado destino=/usr/local/lib/docker/cli-plugins/docker-compose
  case "$(uname -m)" in x86_64) arq=x86_64 ;; aarch64) arq=aarch64 ;; armv7l) arq=armv7 ;;
    *) fail "No hay docker compose para $(uname -m)."; return 1 ;; esac
  url="https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$arq"
  printf 'Los repositorios no traen docker compose. Se descargará de: %s\n' "$url" >&2
  confirmar '¿Descargar e instalar?' || { aviso 'Cancelado.'; return 1; }
  tmp="$(nuevo_temporal)/compose"
  curl -fL --progress-bar --max-time 300 -o "$tmp" "$url" || { fail 'No se pudo descargar.'; return 1; }
  esperado="$(curl -fsSL --max-time 60 "$url.sha256" | awk '{print $1; exit}')"
  [[ -n "$esperado" && "$esperado" == "$(sha256sum "$tmp" | awk '{print $1}')" ]] || { fail 'La suma SHA-256 no coincide. No se instaló.'; return 1; }
  mkdir -p "$(dirname "$destino")" && install -m 0755 "$tmp" "$destino"
}

# Devuelve 0 si FALTA algo, para usar:  faltan_dependencias && return 1
faltan_dependencias(){
  local falta=() c
  for c in curl git unzip tar xz ss; do command -v "$c" >/dev/null 2>&1 || falta+=("$c"); done
  if [[ "$FORMA" == docker ]]; then
    if ! docker_disponible; then falta+=('docker compose')
    elif ! docker info >/dev/null 2>&1; then falta+=('el servicio de Docker, que no responde'); fi
  fi
  ((${#falta[@]})) || return 1
  fail "Falta: $(IFS=,; printf '%s' "${falta[*]}"). Usa primero la opción 1."
}

# --- Node.js (instalación normal) --------------------------------------------------
node_sirve(){ "$1" -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)' >/dev/null 2>&1; }
node_ruta(){
  local n="$RAIZ/node/bin/node"
  if ! node_sirve "$n"; then
    n="$(readlink -f "$(command -v node 2>/dev/null)" 2>/dev/null)"
    # El servicio no puede leer las carpetas personales, donde lo deja nvm.
    [[ "$n" == /usr/* || "$n" == /opt/* ]] && node_sirve "$n" || return 1
  fi
  printf '%s' "$n"
}
# Si el sistema no trae Node.js 22 o posterior, se descarga uno solo para el juego, comprobado con
# las sumas que publica nodejs.org. El del sistema no se toca.
preparar_node(){
  local arq base sumas archivo tmp
  node_ruta >/dev/null && return 0
  case "$(uname -m)" in x86_64) arq=x64 ;; aarch64) arq=arm64 ;;
    *) fail "nodejs.org no ofrece Node.js $NODE_VERSION para $(uname -m)."; return 1 ;; esac
  base="https://nodejs.org/dist/latest-v$NODE_VERSION.x"
  tmp="$(nuevo_temporal)"
  sumas="$(curl -fsSL --max-time 60 "$base/SHASUMS256.txt")" || { fail 'No se pudo consultar nodejs.org (¿hay internet?).'; return 1; }
  archivo="$(awk -v fin="-linux-$arq.tar.xz" 'index($2, fin) { print $2; exit }' <<< "$sumas")"
  [[ "$archivo" =~ ^node-v[0-9.]+-linux-[a-z0-9]+\.tar\.xz$ ]] || { fail "No se encontró Node.js $NODE_VERSION para $arq."; return 1; }
  info "Descargando $archivo para el juego..."
  curl -fL --progress-bar --max-time 600 -o "$tmp/$archivo" "$base/$archivo" || { fail 'No se pudo descargar Node.js.'; return 1; }
  ( cd "$tmp" && grep -F "  $archivo" <<< "$sumas" | sha256sum -c --status ) || { fail 'La suma SHA-256 de Node.js no coincide. No se instaló.'; return 1; }
  mkdir "$tmp/node" && tar -xJf "$tmp/$archivo" -C "$tmp/node" --strip-components=1 --no-same-owner || { fail 'No se pudo extraer Node.js.'; return 1; }
  node_sirve "$tmp/node/bin/node" || { fail 'El Node.js descargado no funciona en este sistema.'; return 1; }
  # Solo hace falta el programa, no npm.
  mkdir -p "$RAIZ/node/bin" && install -m 0755 "$tmp/node/bin/node" "$RAIZ/node/bin/node" && install -m 0644 "$tmp/node/LICENSE" "$RAIZ/node/LICENSE"
}

# --- Obtener el juego: carpeta, .zip o GitHub -----------------------------------------
# Las funciones imprimen «carpeta<TAB>descripción».
# Ecos_de_Valdris_vDDMMAAAAHHMM.zip se ordena por su fecha (AAAAMMDDHHMM), el más reciente primero.
ordenar_zips(){
  local z
  while IFS= read -r z; do
    if [[ "$z" =~ _v([0-9]{2})([0-9]{2})([0-9]{4})([0-9]{4})\.zip$ ]]; then
      printf '%s\t%s\n' "${BASH_REMATCH[3]}${BASH_REMATCH[2]}${BASH_REMATCH[1]}${BASH_REMATCH[4]}" "$z"
    fi
  done | sort -r | cut -f2-
}
elegir_de_lista(){   # la primera es la recomendada
  local titulo="$1" i n; shift
  local lista=("$@")
  if ((${#lista[@]} == 1)); then printf '%s' "${lista[0]}"; return 0; fi
  printf '\n%s\n' "$titulo" >&2
  for i in "${!lista[@]}"; do printf '  %s%d)%s %s\n' "$C_AMAR" $((i + 1)) "$C_FIN" "$(basename "${lista[$i]}")" >&2; done
  n="$(preguntar 'Elige [1]: ')"; n="${n:-1}"
  if [[ "$n" =~ ^[1-9][0-9]{0,3}$ ]] && ((n <= ${#lista[@]})); then printf '%s' "${lista[$((n - 1))]}"
  else fail 'Opción no válida.'; return 1; fi
}
rutas_peligrosas(){ grep -qE '(^/|(^|/)\.\.(/|$)|^[A-Za-z]:|\\)' <<< "$1"; }
buscar_programa(){
  local f
  while IFS= read -r f; do
    es_programa "$(dirname "$f")" && { dirname "$f"; return 0; }
  done < <(find "$1" -maxdepth 4 -type f -name servidor.mjs 2>/dev/null)
  return 1
}
extraer_zip(){   # extraer_zip ARCHIVO NOMBRE
  local lista destino programa
  lista="$(unzip -Z1 "$1" 2>/dev/null)" || { fail "$2 no es un .zip válido."; return 1; }
  if rutas_peligrosas "$lista"; then fail "$2 contiene rutas peligrosas; no se usa."; return 1; fi
  destino="$(nuevo_temporal)"
  unzip -q -o "$1" -d "$destino" >&2; (( $? <= 1 )) || { fail "No se pudo descomprimir $2."; return 1; }
  # Un enlace simbólico podría llevar a copiar archivos de otro sitio.
  if [[ -n "$(find "$destino" -type l -print -quit)" ]]; then fail "$2 contiene enlaces; no se usa."; return 1; fi
  programa="$(buscar_programa "$destino")" || { fail "$2 no trae el juego con inicio de sesión (web/servidor.mjs y web/juego). Usa un paquete más reciente."; return 1; }
  printf '%s\t%s' "$programa" "$2"
}

juego_desde_carpeta(){
  local ruta zips=() zip programa
  ruta="$(preguntar "Carpeta o .zip con el juego [$SCRIPT_DIR]: ")"
  ruta="${ruta:-$SCRIPT_DIR}"; ruta="${ruta%/}"
  if [[ -f "$ruta" ]]; then extraer_zip "$ruta" "$(basename "$ruta")"; return; fi
  [[ -d "$ruta" ]] || { fail "No existe: $ruta"; return 1; }
  # El paquete ya descomprimido manda sobre los .zip que haya al lado.
  for programa in "$ruta/web" "$ruta"; do
    if es_programa "$programa"; then printf '%s\t%s' "$programa" "carpeta $programa"; return 0; fi
  done
  mapfile -t zips < <(find "$ruta" -maxdepth 3 -type f -name 'Ecos_de_Valdris_v*.zip' 2>/dev/null | ordenar_zips)
  if ((${#zips[@]})); then
    zip="$(elegir_de_lista 'Paquetes encontrados (el más reciente primero):' "${zips[@]}")" || return 1
    extraer_zip "$zip" "$(basename "$zip")"; return
  fi
  programa="$(buscar_programa "$ruta")" || { fail "No se encontró el juego en $ruta: debe tener la carpeta web o un Ecos_de_Valdris_v….zip."; return 1; }
  printf '%s\t%s' "$programa" "carpeta $programa"
}

# El token se entrega a git por GIT_ASKPASS: no queda en la dirección, ni en el historial, ni en el
# disco, y se olvida al terminar. Del repositorio solo se descarga el paquete elegido.
juego_desde_github(){
  local usuario token='' tmp repo zips=() zip
  printf 'Repositorio: %s  (rama %s, carpeta %s)\n' "${REPO_URL%.git}" "$REPO_RAMA" "$REPO_CARPETA" >&2
  usuario="$(preguntar 'Usuario de GitHub: ')"; usuario="${usuario//[[:space:]]/}"
  [[ -n "$usuario" ]] || { aviso 'Sin usuario no se puede descargar. Cancelado.'; return 1; }
  printf 'Token de GitHub (no se muestra ni se guarda): ' >&2
  IFS= read -rs token <&3 || true
  printf '\n' >&2
  token="${token//[[:space:]]/}"
  [[ -n "$token" ]] || { aviso 'Sin token no se puede descargar. Cancelado.'; return 1; }

  tmp="$(nuevo_temporal)"; repo="$tmp/repo"
  printf '%s\n' '#!/bin/sh' 'case "$1" in' \
    '  Username*) printf "%s\n" "$ECOS_GIT_USUARIO" ;;' \
    '  *) printf "%s\n" "$ECOS_GIT_TOKEN" ;;' 'esac' > "$tmp/askpass"
  chmod 700 "$tmp/askpass"
  git_github(){
    GIT_ASKPASS="$tmp/askpass" GIT_TERMINAL_PROMPT=0 ECOS_GIT_USUARIO="$usuario" ECOS_GIT_TOKEN="$token" git -c credential.helper= "$@"
  }

  info 'Conectando con GitHub...'
  if ! git_github clone --quiet --depth 1 --filter=blob:none --no-checkout --branch "$REPO_RAMA" "$REPO_URL" "$repo" >&2; then
    fail 'No se pudo descargar desde GitHub. Revisa:'
    fail '  - el usuario y el token (que no esté vencido),'
    fail "  - que el token pueda leer ${REPO_URL%.git} (Contents: Read-only, o «repo» en un token clásico)."
    return 1
  fi
  mapfile -t zips < <(git -C "$repo" ls-tree --name-only HEAD "$REPO_CARPETA/" | grep '/Ecos_de_Valdris_v[0-9]*\.zip$' | ordenar_zips)
  if ((${#zips[@]} == 0)); then
    fail "En la carpeta $REPO_CARPETA de GitHub no hay ningún paquete Ecos_de_Valdris_v….zip."
    fail "Súbelo sin cambiarle el nombre: ${REPO_URL%.git}/tree/$REPO_RAMA/$REPO_CARPETA"
    return 1
  fi
  zip="$(elegir_de_lista 'Versiones en GitHub (la más reciente primero):' "${zips[@]}")" || return 1
  info "Descargando $(basename "$zip")..."
  # Aquí se descarga el archivo, así que todavía hace falta el token.
  if ! git_github -C "$repo" cat-file blob "HEAD:$zip" > "$tmp/paquete.zip"; then
    fail 'Se conectó con GitHub, pero no se pudo descargar el paquete. Vuelve a intentarlo.'; return 1
  fi
  extraer_zip "$tmp/paquete.zip" "GitHub $(basename "$zip")"
}

# --- Poner en marcha --------------------------------------------------------------------
escribir_servicio(){
  local node proxy
  node="$(node_ruta)" || { fail 'Falta Node.js.'; return 1; }
  proxy="$(leer_conf "$CONFIG" PROXY)"
  cat > "$UNIDAD" <<EOF
# Lo escribe Instalar_Ecos_de_Valdris_Debian.sh: los cambios a mano se pierden al actualizar.
[Unit]
Description=Ecos de Valdris
After=network-online.target
Wants=network-online.target

[Service]
User=$USUARIO
Group=$USUARIO
ExecStart=$node $APP/servidor.mjs --host 0.0.0.0 --puerto $(puerto_actual) --web $APP/juego --datos $DATOS${proxy:+ --proxy $proxy}
Restart=on-failure
RestartSec=2
UMask=0077
# Solo puede escribir en la carpeta de las cuentas.
ProtectSystem=strict
ReadWritePaths=$DATOS
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
NoNewPrivileges=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
RestrictNamespaces=yes
LockPersonality=yes
SystemCallArchitectures=native
CapabilityBoundingSet=
MemoryMax=512M

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}

escribir_docker(){
  cat > "$RAIZ/Dockerfile" <<EOF
FROM node:$NODE_VERSION-slim
WORKDIR /app
COPY web/ web/
# Sin privilegios, no como root.
USER $UID_DOCKER:$UID_DOCKER
CMD ["sh", "-c", "exec node web/servidor.mjs --host 0.0.0.0 --puerto \$PUERTO --web web/juego --datos datos \${PROXY:+--proxy \$PROXY}"]
EOF
  cat > "$RAIZ/docker-compose.yml" <<'EOF'
# Lo escribe Instalar_Ecos_de_Valdris_Debian.sh: los cambios a mano se pierden al actualizar.
# network_mode: host => el juego responde en las direcciones de este equipo y ve la de cada visita.
# El puerto y el proxy están en ecos.env; las cuentas, en ./datos.
services:
  juego:
    build: .
    image: ecos-valdris
    container_name: ecos-valdris
    restart: unless-stopped
    network_mode: host
    env_file: ecos.env
    read_only: true
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    volumes:
      - ./datos:/app/datos
EOF
  printf '%s\n' '*' '!web' > "$RAIZ/.dockerignore"
}

preparar(){   # usuario, permisos y archivos del servicio o del contenedor
  mkdir -p "$DATOS" && chmod 755 "$RAIZ" || return 1
  chown -R root:root "$APP" && chmod -R u=rwX,go=rX "$APP" || return 1
  if [[ "$FORMA" == docker ]]; then
    chown -R "$UID_DOCKER:$UID_DOCKER" "$DATOS" && chmod 700 "$DATOS" && escribir_docker
  else
    id "$USUARIO" >/dev/null 2>&1 || useradd --system --user-group --home-dir "$RAIZ" --no-create-home --shell /usr/sbin/nologin "$USUARIO" || return 1
    chown -R "$USUARIO:$USUARIO" "$DATOS" && chmod 700 "$DATOS" && preparar_node && escribir_servicio
  fi
}

detener(){ if [[ "$FORMA" == docker ]]; then dc stop >/dev/null 2>&1; else systemctl stop "$SERVICIO" 2>/dev/null; fi; }
salud(){ curl -fs --max-time 2 "http://127.0.0.1:$(puerto_actual)/salud" 2>/dev/null; }
registros(){ if [[ "$FORMA" == docker ]]; then dc logs --tail "${1:-60}"; else journalctl -u "$SERVICIO" -n "${1:-60}" --no-pager; fi; }

arrancar(){   # arrancar [construir]
  local i
  info 'Iniciando el juego...'
  if [[ "$FORMA" == docker ]]; then
    if [[ "${1:-}" == construir ]]; then
      info 'Preparando el contenedor (la primera vez tarda unos minutos)...'
      dc build >&2 || { fail 'No se pudo construir el contenedor (el motivo está arriba).'; return 1; }
    fi
    # Se vuelve a crear para que lea los cambios de ecos.env.
    dc up -d --force-recreate >&2 || { fail 'No se pudo iniciar el contenedor.'
      aviso 'Si este equipo es un contenedor LXC (Proxmox, por ejemplo), activa «nesting» en sus opciones.'; return 1; }
  else
    systemctl enable "$SERVICIO" >/dev/null 2>&1
    systemctl restart "$SERVICIO"
  fi
  for i in {1..40}; do
    if salud | grep -q '"ecos-de-valdris"'; then ok 'El juego está funcionando.'; return 0; fi
    if [[ "$FORMA" == normal ]] && systemctl is-failed --quiet "$SERVICIO"; then break; fi
    sleep 1
  done
  fail 'El juego no arrancó. Últimas líneas del registro:'
  registros 20 2>&1 | sed 's/^/    /' >&2
  return 1
}

mostrar_acceso(){
  local puerto dominio ip codigo=''
  puerto="$(puerto_actual)"; dominio="$(leer_conf "$CONFIG" DOMINIO)"
  [[ -s "$DATOS/codigo-inicial.txt" && ! -s "$DATOS/cuentas.json" ]] && codigo="$(tr -cd 'a-z0-9-' < "$DATOS/codigo-inicial.txt")"
  printf '\nAbre el juego en:\n'
  [[ -n "$dominio" ]] && printf '  https://%s/%s\n' "$dominio" "${codigo:+#inicio=$codigo}"
  for ip in $(hostname -I 2>/dev/null); do [[ "$ip" == *:* ]] || printf '  http://%s:%s/%s\n' "$ip" "$puerto" "${codigo:+#inicio=$codigo}"; done
  if [[ -n "$codigo" ]]; then
    printf '\nFalta crear al administrador: hazlo en cualquiera de esas direcciones.\nCódigo de instalación: %s (deja de servir al crear la primera cuenta)\n' "$codigo"
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
    aviso "El cortafuegos (ufw) está activo. Para entrar desde otros equipos:  ufw allow $puerto/tcp"
  fi
  [[ -n "$dominio" ]] || aviso 'Sin HTTPS las contraseñas viajan sin cifrar. Para jugar desde internet usa la opción 17.'
}

administrador(){
  exigir_instalado || return 1
  local correo="${1:-}"
  [[ -n "$correo" ]] || correo="$(preguntar 'Correo del administrador (si ya existe, recibe una contraseña nueva): ')"
  correo="${correo//[[:space:]]/}"
  correo_valido "$correo" || { fail 'Correo no válido.'; return 1; }
  if [[ "$FORMA" == docker ]]; then dc exec -T juego node web/servidor.mjs --datos datos --admin "$correo" </dev/null
  else runuser -u "$USUARIO" -- "$(node_ruta)" "$APP/servidor.mjs" --datos "$DATOS" --admin "$correo" </dev/null
  fi || { fail 'No se pudo crear al administrador. El juego tiene que estar iniciado.'; return 1; }
  aviso 'Anota la contraseña provisional: no se vuelve a mostrar.'
}

# --- Respaldos ----------------------------------------------------------------------------
# Las sesiones abiertas no se respaldan: al restaurar, cada persona vuelve a entrar.
crear_respaldo(){   # crear_respaldo MOTIVO [CARPETA]: imprime la ruta del .tar.gz
  local motivo="$1" carpeta="${2:-$RESPALDOS}" tmp archivo
  tmp="$(nuevo_temporal)/ecos-valdris"
  mkdir -p "$carpeta" "$tmp/datos" || { fail "No se pudo crear $carpeta"; return 1; }
  [[ "$carpeta" == "$RESPALDOS" ]] && chmod 700 "$carpeta"
  cp -a "$APP" "$tmp/web" && cp -a "$CONFIG" "$tmp/ecos.env" || { fail 'No se pudo copiar el juego.'; return 1; }
  if [[ -f "$DATOS/cuentas.json" ]]; then cp -a "$DATOS/cuentas.json" "$tmp/datos/" || { fail 'No se pudieron copiar las cuentas.'; return 1; }; fi
  printf 'Fecha: %s\nMotivo: %s\nEquipo: %s\nVersión: %s\n' "$(date '+%F %T')" "$motivo" "$(hostname)" "$(version_de "$APP")" > "$tmp/info.txt"
  archivo="$carpeta/${PREFIJO}_${motivo}_$(date +%Y-%m-%d_%H%M%S).tar.gz"
  ( umask 077; tar -czf "$archivo" -C "$(dirname "$tmp")" ecos-valdris ) || { rm -f -- "$archivo"; fail 'No se pudo crear el respaldo.'; return 1; }
  printf '%s' "$archivo"
}
extraer_respaldo(){   # imprime la carpeta extraída
  local lista tmp nombre; nombre="$(basename "$1")"
  lista="$(tar -tzf "$1" 2>/dev/null)" || { fail "$nombre no es un respaldo válido."; return 1; }
  if rutas_peligrosas "$lista"; then fail "$nombre contiene rutas peligrosas; no se usa."; return 1; fi
  tmp="$(nuevo_temporal)"
  tar -xzf "$1" -C "$tmp" --no-same-owner || { fail 'No se pudo extraer el respaldo.'; return 1; }
  if ! es_programa "$tmp/ecos-valdris/web" || [[ -n "$(find "$tmp" -type l -print -quit)" ]]; then fail "$nombre no es un respaldo de Ecos de Valdris."; return 1; fi
  printf '%s' "$tmp/ecos-valdris"
}
copiar_programa(){   # reemplaza web/ de una vez: nunca queda a medio copiar
  rm -rf -- "$APP.nuevo"; mkdir -p "$RAIZ" && cp -r "$1" "$APP.nuevo" || { rm -rf -- "$APP.nuevo"; return 1; }
  rm -rf -- "$APP" && mv "$APP.nuevo" "$APP"
}
copiar_cuentas(){   # copiar_cuentas CARPETA: si trae cuentas, reemplazan a las actuales
  [[ -f "$1/cuentas.json" ]] || return 0
  mkdir -p "$DATOS" && cp "$1/cuentas.json" "$DATOS/cuentas.json" && rm -f -- "$DATOS/codigo-inicial.txt" "$DATOS/sesiones.json"
}
volver_atras(){   # volver_atras RESPALDO [con-cuentas]
  local carpeta
  aviso 'Volviendo a como estaba antes...'
  detener
  if ! { carpeta="$(extraer_respaldo "$1")" && copiar_programa "$carpeta/web" && cp "$carpeta/ecos.env" "$CONFIG"; }; then
    fail "Restaura a mano con la opción 13: $1"; return 1
  fi
  if [[ "${2:-}" == con-cuentas ]]; then
    rm -f -- "$DATOS/cuentas.json"
    copiar_cuentas "$carpeta/datos" || { fail "Restaura a mano con la opción 13: $1"; return 1; }
  fi
  # Si no se puede construir (sin internet, por ejemplo), queda la imagen de Docker anterior.
  if preparar && { arrancar construir || { [[ "$FORMA" == docker ]] && arrancar; }; }; then ok 'El juego quedó como estaba.'
  else fail "Tampoco arrancó la versión anterior. Revisa la opción 10. Respaldo: $1"; fi
}

# --- Instalar y actualizar -------------------------------------------------------------------
pedir_puerto(){   # pedir_puerto SUGERIDO
  local p
  p="$(preguntar "Puerto [$1]: ")"; p="${p:-$1}"
  puerto_valido "$p" || { fail 'Puerto no válido: usa uno entre 1024 y 65535.'; return 1; }
  if puerto_ocupado "$p"; then fail "El puerto $p ya está en uso por otro programa."; return 1; fi
  printf '%s' "$p"
}

# El primer instalador publicaba el juego con nginx. Se retira para que no queden dos.
retirar_anterior(){
  local sitio=/etc/nginx/sites-available/ecos-valdris enlace=/etc/nginx/sites-enabled/ecos-valdris viejo=/var/lib/ecos-valdris
  [[ -e "$sitio" || -e "$enlace" || -d /usr/local/lib/ecos-valdris ]] || return 0
  aviso 'Este equipo tiene el juego publicado con el instalador anterior (nginx).'
  confirmar '¿Retirarlo y seguir? Las cuentas se copian a la instalación nueva' || { aviso 'Cancelado.'; return 1; }
  systemctl disable --now "$SERVICIO" >/dev/null 2>&1 || true
  rm -f -- "$enlace" "$sitio" "$sitio.anterior" "$UNIDAD" /etc/nginx/snippets/ecos-valdris-salas.conf /etc/nginx/snippets/ecos-valdris-cabeceras.conf
  rm -rf -- /var/www/ecos-valdris /usr/local/lib/ecos-valdris
  systemctl daemon-reload
  if command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then systemctl reload nginx 2>/dev/null || true; fi
  copiar_cuentas "$viejo" || { fail "No se pudieron copiar las cuentas de $viejo."; return 1; }
}

instalar_o_actualizar(){   # instalar_o_actualizar instalar|actualizar carpeta|github
  local modo="$1" fuente="$2" linea origen puerto respaldo='' correo=''
  if [[ "$modo" == instalar ]] && instalado; then aviso 'Ya está instalado. Usa «Actualizar» (opciones 4 y 5).'; return 1; fi
  if [[ "$modo" == actualizar ]] && ! instalado; then aviso 'Todavía no está instalado. Usa «Instalar» (opciones 2 y 3).'; return 1; fi
  faltan_dependencias && return 1
  linea="$("juego_desde_$fuente")" || return 1
  origen="${linea%%$'\t'*}"
  printf '\n' >&2
  if [[ "$modo" == instalar ]]; then
    retirar_anterior || return 1
    info "Instalación nueva en $RAIZ, versión $(version_de "$origen"), desde: ${linea#*$'\t'}"
    puerto="$(pedir_puerto "$PUERTO_DEFECTO")" || return 1
    if [[ ! -s "$DATOS/cuentas.json" ]]; then
      correo="$(preguntar 'Correo del administrador (Enter para crearlo después en la página): ')"; correo="${correo//[[:space:]]/}"
      [[ -z "$correo" ]] || correo_valido "$correo" || { fail 'Correo no válido.'; return 1; }
    fi
  else
    info "Actualización de $(version_de "$APP") a $(version_de "$origen"), desde: ${linea#*$'\t'}"
    info 'Antes se guarda un respaldo. Las cuentas se conservan. Se cortan las partidas en red que haya en curso.'
  fi
  confirmar '¿Continuar?' || { aviso 'Cancelado.'; return 1; }
  if [[ "$modo" == actualizar ]]; then
    respaldo="$(crear_respaldo antes-de-actualizar)" || { fail 'No se cambió nada.'; return 1; }
    ok "Respaldo: $respaldo"
    detener
  else
    escribir_conf PUERTO "$puerto"
  fi
  info 'Copiando el juego...'
  if ! { copiar_programa "$origen" && preparar && arrancar construir; }; then
    if [[ "$modo" == actualizar ]]; then volver_atras "$respaldo"; else deshacer_instalacion; fi
    return 1
  fi
  ok "Versión instalada: $(version_de "$APP")"
  if [[ -n "$correo" ]]; then administrador "$correo"; fi
  mostrar_acceso
}

quitar_del_sistema(){
  if [[ "$FORMA" == docker ]]; then dc down --rmi local >/dev/null 2>&1; docker image rm ecos-valdris >/dev/null 2>&1
  else systemctl disable --now "$SERVICIO" >/dev/null 2>&1; rm -f -- "$UNIDAD"; systemctl daemon-reload; fi
  return 0
}
# Una instalación nueva que no arrancó no debe impedir volver a intentarlo. Las cuentas no se tocan.
deshacer_instalacion(){
  quitar_del_sistema
  rm -rf -- "$APP" "$CONFIG"
  aviso 'La instalación no terminó y se deshizo. Corrige el problema de arriba y vuelve a intentarlo.'
}

# --- Estado y servicio -------------------------------------------------------------------------
resumen(){   # una línea por forma, sin cambiar la que se está usando
  local antes="${FORMA:-normal}" f estado
  for f in normal docker; do
    usar "$f"
    if instalado; then
      if [[ -n "$(salud)" ]]; then estado="${C_VERDE}funcionando${C_FIN}"; else estado="${C_ROJO}detenida${C_FIN}"; fi
      printf '%s%s:%s %s, puerto %s, versión %s\n' "$C_GRIS" "$TITULO" "$C_FIN" "$estado" "$(puerto_actual)" "$(version_de "$APP")"
    else printf '%s%s:%s no está\n' "$C_GRIS" "$TITULO" "$C_FIN"; fi
  done
  usar "$antes"
}
ver_estado(){
  exigir_instalado || return 1
  local s n
  s="$(salud)"
  printf 'Carpeta:     %s\nVersión:     %s\nEstado:      %s\n' "$RAIZ" "$(version_de "$APP")" "$([[ -n "$s" ]] && echo funcionando || echo 'no responde')"
  if [[ -n "$s" ]]; then
    printf 'Salas:       %s\nJugadores:   %s\n' "$(sed -n 's/.*"salas":\([0-9]*\).*/\1/p' <<< "$s")" "$(sed -n 's/.*"jugadores":\([0-9]*\).*/\1/p' <<< "$s")"
  fi
  if [[ "$FORMA" == docker ]]; then dc ps
  else printf 'Node.js:     %s\nAl encender: %s\n' "$("$(node_ruta)" --version 2>&1)" "$(systemctl is-enabled "$SERVICIO" 2>/dev/null || echo no)"; fi
  n="$(find "$RESPALDOS" -maxdepth 1 -name '*.tar.gz' 2>/dev/null | wc -l)"
  printf 'Respaldos:   %s en %s\n' "$n" "$RESPALDOS"
  mostrar_acceso
}
cambiar_puerto(){
  exigir_instalado || return 1
  local actual nuevo; actual="$(puerto_actual)"
  nuevo="$(preguntar "Puerto nuevo (actual $actual): ")"
  [[ -n "$nuevo" && "$nuevo" != "$actual" ]] || { aviso 'Sin cambios.'; return 0; }
  puerto_valido "$nuevo" || { fail 'Puerto no válido: usa uno entre 1024 y 65535.'; return 1; }
  if puerto_ocupado "$nuevo"; then fail "El puerto $nuevo ya está en uso."; return 1; fi
  escribir_conf PUERTO "$nuevo"
  if preparar && arrancar; then mostrar_acceso
  else aviso "Volviendo al puerto $actual..."; escribir_conf PUERTO "$actual"; preparar && arrancar; return 1; fi
}

# Dominio con HTTPS mediante Nginx Proxy Manager u otro proxy.
configurar_internet(){
  exigir_instalado || return 1
  local dominio proxy antes_d antes_p
  antes_d="$(leer_conf "$CONFIG" DOMINIO)"; antes_p="$(leer_conf "$CONFIG" PROXY)"
  dominio="$(preguntar "Dominio público, p. ej. juego.midominio.cl [$antes_d] (- para quitar): ")"
  dominio="${dominio:-$antes_d}"; [[ "$dominio" == - ]] && dominio=''
  dominio="${dominio#http://}"; dominio="${dominio#https://}"; dominio="${dominio%%/*}"
  [[ "$dominio" =~ ^[A-Za-z0-9.-]*$ ]] || { fail 'Dominio no válido.'; return 1; }
  proxy="$(preguntar "IP desde la que se conecta el proxy [$antes_p] (- para quitar): ")"
  proxy="${proxy:-$antes_p}"; [[ "$proxy" == - ]] && proxy=''; proxy="${proxy//[[:space:]]/}"
  [[ "$proxy" =~ ^[0-9a-fA-F.:,]*$ ]] || { fail 'IP no válida.'; return 1; }
  escribir_conf DOMINIO "$dominio"; escribir_conf PROXY "$proxy"
  if ! { preparar && arrancar; }; then
    aviso 'Volviendo a la configuración anterior...'
    escribir_conf DOMINIO "$antes_d"; escribir_conf PROXY "$antes_p"; preparar && arrancar; return 1
  fi
  if [[ -n "$dominio" ]]; then
    printf '\nEn Nginx Proxy Manager crea un «Proxy Host»:\n'
    printf '  Domain Names: %s\n  Scheme: http    Forward Port: %s\n  Forward Hostname / IP: la dirección de este equipo\n' "$dominio" "$(puerto_actual)"
    printf '  Activa «Websockets Support» (sin eso no funciona el multijugador).\n  En SSL, pide el certificado y activa «Force SSL».\n'
    [[ -n "$proxy" ]] || aviso 'Sin la IP del proxy, los intentos fallidos de contraseña de todas las personas se cuentan juntos y pueden bloquear el ingreso. Vuelve a esta opción para indicarla.'
  else ok 'Sin dominio público.'; fi
}

# --- Respaldar, restaurar, traer cuentas y desinstalar -------------------------------------------
respaldo_manual(){
  exigir_instalado || return 1
  local carpeta archivo
  carpeta="$(preguntar "Carpeta donde guardar el respaldo [$RESPALDOS]: ")"
  archivo="$(crear_respaldo manual "${carpeta:-$RESPALDOS}")" || return 1
  ok "Respaldo creado: $archivo ($(du -h "$archivo" | cut -f1))"
  printf 'Incluye el juego, las cuentas y la configuración. Guárdalo en un lugar seguro.\n'
  printf 'Para llevarlo a otro equipo: copia ese archivo y este instalador, y usa las opciones 1 y 13.\n'
}

restaurar_respaldo(){
  faltan_dependencias && return 1
  local lista=() archivo='Otro archivo' carpeta puerto actual=''
  mapfile -t lista < <(find "$RESPALDOS" "$SCRIPT_DIR" -maxdepth 1 -type f -name 'ecos-valdris*.tar.gz' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | cut -f2-)
  if ((${#lista[@]})); then
    archivo="$(elegir_de_lista 'Respaldos encontrados (el más reciente primero):' "${lista[@]}" 'Otro archivo')" || return 1
  fi
  [[ "$archivo" != 'Otro archivo' ]] || archivo="$(preguntar 'Ruta del respaldo (.tar.gz): ')"
  [[ -f "$archivo" ]] || { fail "No existe: $archivo"; return 1; }
  carpeta="$(extraer_respaldo "$archivo")" || return 1
  sed 's/^/  /' "$carpeta/info.txt" >&2 2>/dev/null
  if instalado; then
    aviso 'Se reemplazarán el juego Y las cuentas actuales por los del respaldo.'
    [[ "$(preguntar 'Escribe RESTAURAR para continuar: ')" == RESTAURAR ]] || { aviso 'Cancelado.'; return 1; }
    actual="$(crear_respaldo antes-de-restaurar)" || { fail 'No se cambió nada.'; return 1; }
    ok "Estado actual guardado en: $actual"
    detener
  else
    retirar_anterior || return 1
    puerto="$(leer_conf "$carpeta/ecos.env" PUERTO "$PUERTO_DEFECTO")"; puerto_valido "$puerto" || puerto="$PUERTO_DEFECTO"
    puerto="$(pedir_puerto "$puerto")" || return 1
    confirmar '¿Continuar?' || { aviso 'Cancelado.'; return 1; }
    # El dominio y el proxy son de cada equipo: se vuelven a indicar con la opción 17.
    escribir_conf PUERTO "$puerto"
  fi
  if ! { copiar_programa "$carpeta/web" && copiar_cuentas "$carpeta/datos" && preparar && arrancar construir; }; then
    if [[ -n "$actual" ]]; then volver_atras "$actual" con-cuentas; else deshacer_instalacion; fi
    return 1
  fi
  ok "Restaurado desde $(basename "$archivo")."
  mostrar_acceso
}

cargar_cuentas(){
  exigir_instalado || return 1
  local ruta respaldo
  ruta="$(preguntar "Carpeta datos o archivo cuentas.json traído de Windows [$SCRIPT_DIR/datos]: ")"; ruta="${ruta:-$SCRIPT_DIR/datos}"; ruta="${ruta%/}"
  [[ -f "$ruta" ]] && ruta="$(dirname "$ruta")"
  [[ -f "$ruta/cuentas.json" ]] || { fail "No existe: $ruta/cuentas.json"; return 1; }
  grep -q '"email"' "$ruta/cuentas.json" || { fail 'Ese archivo no tiene cuentas de Ecos de Valdris.'; return 1; }
  aviso 'Las cuentas actuales se REEMPLAZAN por las del archivo.'
  [[ "$(preguntar 'Escribe REEMPLAZAR para continuar: ')" == REEMPLAZAR ]] || { aviso 'Cancelado.'; return 1; }
  respaldo="$(crear_respaldo antes-de-cargar-cuentas)" || { fail 'No se cambió nada.'; return 1; }
  ok "Respaldo: $respaldo"
  detener
  if copiar_cuentas "$ruta" && preparar && arrancar; then ok 'Cuentas cargadas. Cada persona entra con su misma contraseña.'
  else volver_atras "$respaldo" con-cuentas; return 1; fi
}

desinstalar(){
  exigir_instalado || return 1
  local final
  aviso "Se eliminará el juego y $RAIZ, con las cuentas."
  if confirmar '¿Guardar antes un respaldo final? (recomendado)'; then
    final="$(crear_respaldo antes-de-desinstalar)" || { fail 'No se eliminó nada.'; return 1; }
    ok "Respaldo final: $final"
  fi
  [[ "$(preguntar 'Escribe DESINSTALAR para continuar: ')" == DESINSTALAR ]] || { aviso 'Cancelado.'; return 1; }
  quitar_del_sistema
  rm -rf -- "$RAIZ"
  [[ "$FORMA" == normal ]] && userdel "$USUARIO" >/dev/null 2>&1
  ok 'Juego desinstalado.'
  [[ -d "$RESPALDOS" ]] && printf 'Los respaldos se conservan en %s\n' "$RESPALDOS"
  return 0
}

# --- Menús -------------------------------------------------------------------------------------------
menu_forma(){
  local opcion
  while true; do
    limpiar
    printf '%s\n' "${C_CIAN}Ecos de Valdris · $TITULO${C_FIN}"
    resumen
    printf '\n%sInstalación%s\n' "$C_GRIS" "$C_FIN"
    if [[ "$FORMA" == docker ]]; then opcion_menu 1 'Instalar dependencias (Docker, compose, git)'; else opcion_menu 1 'Instalar dependencias'; fi
    opcion_menu 2  'Instalar desde la carpeta o un .zip'
    opcion_menu 3  'Instalar desde GitHub (usuario y token)'
    opcion_menu 4  'Actualizar desde la carpeta o un .zip'
    opcion_menu 5  'Actualizar desde GitHub (usuario y token)'
    printf '%sServicio%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 6  'Ver estado y dirección'
    opcion_menu 7  'Iniciar'
    opcion_menu 8  'Detener'
    opcion_menu 9  'Reiniciar'
    opcion_menu 10 'Ver registros'
    opcion_menu 11 'Cambiar puerto'
    printf '%sRespaldos%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 12 'Crear respaldo (juego y cuentas)'
    opcion_menu 13 'Restaurar o reinstalar desde un respaldo'
    opcion_menu 14 'Desinstalar'
    printf '%sCuentas%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 15 'Cargar las cuentas de Windows (cuentas.json)'
    opcion_menu 16 'Crear o recuperar al administrador'
    printf '%sInternet%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 17 'Dominio con HTTPS (Nginx Proxy Manager)'
    opcion_menu 0  'Volver'
    printf '\nOpción: '
    IFS= read -r opcion <&3 || { printf '\n'; return; }
    printf '\n'
    case "$opcion" in
      1)  instalar_dependencias ;;
      2)  instalar_o_actualizar instalar carpeta ;;
      3)  instalar_o_actualizar instalar github ;;
      4)  instalar_o_actualizar actualizar carpeta ;;
      5)  instalar_o_actualizar actualizar github ;;
      6)  ver_estado ;;
      7 | 9) exigir_instalado && arrancar ;;
      8)  exigir_instalado && detener && ok 'Juego detenido.' ;;
      10) exigir_instalado && registros ;;
      11) cambiar_puerto ;;
      12) respaldo_manual ;;
      13) restaurar_respaldo ;;
      14) desinstalar ;;
      15) cargar_cuentas ;;
      16) administrador ;;
      17) configurar_internet ;;
      0 | q | Q) return ;;
      *) continue ;;
    esac
    vaciar_temporales
    printf '\n'; pausa
  done
}

while true; do
  limpiar
  printf '%s\n' "${C_CIAN}Ecos de Valdris · Instalador v$VERSION_INSTALADOR${C_FIN}"
  resumen
  printf '\n'
  opcion_menu 1 'Instalación normal (Node.js y servicio de Debian)'
  opcion_menu 2 'Instalación con Docker'
  opcion_menu 0 'Salir'
  printf '\nOpción: '
  IFS= read -r principal <&3 || break
  printf '\n'
  case "$principal" in
    1) usar normal; menu_forma ;;
    2) usar docker; menu_forma ;;
    0 | q | Q) break ;;
  esac
done
