#!/usr/bin/env bash
# ===========================================================================
# Seshat Horario - Instalador v1.0 (Debian normal + Docker, todo en uno)
# ---------------------------------------------------------------------------
# Un solo script con menu para dos formas de instalar. La base de datos es SQLite.
#   1) Normal: Python + servicio systemd
#        /opt/seshat-horario/          programa en web/, datos en datos/
#        servicio: seshat-horario      respaldos: /var/backups/seshat-horario
#   2) Docker: contenedor + docker compose
#        /opt/seshat-horario-docker/   programa en web/, datos en datos/
#
# Actualizar = se respalda todo, se copia el programa nuevo y los datos se CONSERVAN.
# Normal: si la version nueva no arranca, vuelve sola a la anterior.
# Los datos de Windows (horario.db) se cargan desde el menu.
#
# GitHub: https://github.com/llancor/seshat/tree/main/Seshat_Horario (pide usuario y token).
# Variables opcionales: SESHAT_DIR, SESHAT_DIR_DOCKER, SESHAT_RESPALDOS, SESHAT_REPO_URL,
# SESHAT_REPO_BRANCH, SESHAT_REPO_CARPETA, SESHAT_PYTHON.
# Si el Python del sistema es anterior a 3.10 (p. ej. 3.8 en Ubuntu 20.04), la instalacion
# normal descarga uno propio en /opt/seshat-horario/python sin tocar el del sistema.
# Uso:  sudo bash Instalar_Seshat_Horario_SQLite_GitHub-Token_v2.0.sh
# ===========================================================================
set -uo pipefail

VERSION_INSTALADOR='1.0.5'
INSTALL_ROOT="${SESHAT_DIR:-/opt/seshat-horario}"
ROOT_DOCKER="${SESHAT_DIR_DOCKER:-/opt/seshat-horario-docker}"
APP_DIR="$INSTALL_ROOT/web"
DATOS="$INSTALL_ROOT/datos"
VENV="$INSTALL_ROOT/venv"
PY_PROPIO="$INSTALL_ROOT/python"
PY_VERSION="${SESHAT_PYTHON:-3.12}"
CONFIG="$INSTALL_ROOT/seshat.conf"
INTERNET="$INSTALL_ROOT/internet.conf"
RESPALDOS="${SESHAT_RESPALDOS:-/var/backups/seshat-horario}"
SERVICIO='seshat-horario'
UNIDAD="/etc/systemd/system/$SERVICIO.service"
USUARIO='seshathorario'
PUERTO_DEFECTO=5002
REPO_URL="${SESHAT_REPO_URL:-https://github.com/llancor/seshat.git}"
REPO_BRANCH="${SESHAT_REPO_BRANCH:-main}"
REPO_CARPETA="${SESHAT_REPO_CARPETA:-Seshat_Horario}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE='horario.db'
# Al copiar el programa nunca se copian datos ni basura.
EXCLUIR=(--exclude '*.db' --exclude '*.db-wal' --exclude '*.db-shm' --exclude '*.db-journal'
         --exclude '__pycache__/' --exclude '.venv/' --exclude 'venv/' --exclude '*.pyc'
         --exclude '.git/' --exclude '.claude/')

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
pausa(){ read -rp 'Presiona Enter para volver al menú...' _ </dev/tty || true; }
preguntar(){ local r; read -rp "$1" r </dev/tty || r=''; printf '%s' "$r"; }
confirmar(){ [[ "$(preguntar "$1 (s/N): ")" =~ ^[sS]$ ]]; }
opcion_menu(){ printf '  %s%2s)%s %s\n' "$C_AMAR" "$1" "$C_FIN" "$2"; }

# Debe correr como root (escribe en /opt y crea el servicio). Si no, se relanza con sudo
# (para usar las variables SESHAT_* ejecútalo directamente como root: sudo -E o su).
if [[ $EUID -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then exec sudo -E bash "$0" "$@"; fi
  fail 'Ejecuta este instalador como root:  su -c "bash Instalar_Seshat_Horario_SQLite_GitHub-Token_v2.0.sh"'
  exit 1
fi

# Temporales: todos dentro de una carpeta de la sesión, creada aquí (proceso principal)
# para que también se borren los creados dentro de $( ... ). Se vacía tras cada opción.
SESION_TMP="$(mktemp -d /tmp/seshat-horario.XXXXXX)"
chmod 700 "$SESION_TMP"
nuevo_temporal(){ mktemp -d "$SESION_TMP/t.XXXXXX"; }
vaciar_temporales(){ find "$SESION_TMP" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true; }
trap 'rm -rf -- "$SESION_TMP"' EXIT

instalado(){ [[ -f "$APP_DIR/app.py" ]]; }
es_programa(){ [[ -f "$1/app.py" && -f "$1/templates/base.html" && -f "$1/requirements.txt" ]]; }
leer_puerto(){ local p=''; [[ -f "$CONFIG" ]] && p="$(sed -n 's/^PUERTO=\([0-9]\+\)$/\1/p' "$CONFIG" | head -n1)"; printf '%s' "${p:-$PUERTO_DEFECTO}"; }
puerto_ocupado(){ ss -ltnH "sport = :$1" 2>/dev/null | grep -q .; }
puerto_valido(){ [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 )); }
# En Docker la página corre con un usuario sin privilegios, que no puede usar puertos menores a 1024.
UID_DOCKER=10001
puerto_docker_valido(){ puerto_valido "$1" && (( $1 >= 1024 )); }
datos_docker_propios(){ chown -R "$UID_DOCKER:$UID_DOCKER" "$ROOT_DOCKER/datos" && chmod 750 "$ROOT_DOCKER/datos"; }

# --- 1) Dependencias ---------------------------------------------------------
instalar_dependencias(){
  info 'Instalando dependencias del sistema...'
  info '[1/3] Actualizando la lista de paquetes (apt-get update)...'
  # Un repositorio ignorado (reloj desfasado, mirror caído) hace que update devuelva error aunque
  # los demás se actualicen: se avisa y se sigue; si falta algún paquete, el install lo dirá.
  if ! apt-get -o Dpkg::Progress-Fancy=0 update </dev/null; then
    aviso 'apt-get update dio errores (¿sin internet, repositorio caído o reloj desfasado? revisa «date»); se intenta seguir.'
  fi
  info '[2/3] Instalando: python3, venv, pip, unzip, git, rsync, curl, sqlite3, iproute2, tar...'
  DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Progress-Fancy=0 install -y \
    python3 python3-venv python3-pip unzip git rsync curl ca-certificates sqlite3 iproute2 tar </dev/null \
    || { fail 'No se pudieron instalar las dependencias (ver el detalle arriba).'; return 1; }
  info '[3/3] Verificando...'
  local c falta=0
  for c in python3 unzip rsync curl git sqlite3 ip; do
    if command -v "$c" >/dev/null 2>&1; then ok "$c: disponible"; else aviso "$c: NO quedó instalado"; falta=1; fi
  done
  (( falta )) && return 1
  ok "Dependencias instaladas. $(python3 --version 2>&1)"
  python_sirve python3 || info "Ese Python es anterior a 3.10: al instalar se descargará Python $PY_VERSION solo para Seshat Horario."
}

# Devuelve 0 (verdadero) si FALTA algo, para usar:  faltan_dependencias && return 1
faltan_dependencias(){
  local falta=() c
  for c in python3 unzip rsync curl tar; do command -v "$c" >/dev/null 2>&1 || falta+=("$c"); done
  [[ "${1:-}" == git ]] && { command -v git >/dev/null 2>&1 || falta+=(git); }
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import venv, ensurepip' >/dev/null 2>&1 || falta+=(python3-venv)
    # Con 3.8 o 3.9 se puede instalar igual: obtener_python descarga uno más nuevo.
    if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)'; then
      fail "El Python del sistema es demasiado antiguo: se necesita 3.8 o superior ($(python3 --version 2>&1))."; return 0
    fi
  fi
  if ((${#falta[@]})); then fail "Faltan dependencias: ${falta[*]}. Usa primero la opción 1."; return 0; fi
  return 1
}

# --- Paquetes .zip de código ---------------------------------------------------
# Clave para ordenar Seshat_Horario_vDDMMAAAAHHMM.zip por fecha real (AAAAMMDDHHMM).
clave_zip(){
  local b; b="$(basename "$1")"
  if [[ "$b" =~ _v([0-9]{2})([0-9]{2})([0-9]{4})([0-9]{4})\.zip$ ]]; then
    printf '%s%s%s%s' "${BASH_REMATCH[3]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}" "${BASH_REMATCH[4]}"
  else
    printf '000000000000'
  fi
}

# Lista numerada (la primera es la recomendada) y devuelve la elegida por stdout.
elegir_de_lista(){
  local titulo="$1"; shift
  local lista=("$@") i opcion
  if ((${#lista[@]} == 1)); then printf '%s' "${lista[0]}"; return 0; fi
  printf '\n%s\n' "$titulo" >&2
  for i in "${!lista[@]}"; do printf '  %s%d)%s %s\n' "$C_AMAR" $((i + 1)) "$C_FIN" "$(basename "${lista[$i]}")" >&2; done
  opcion="$(preguntar 'Elige [1]: ')"; opcion="${opcion:-1}"
  if [[ "$opcion" =~ ^[0-9]+$ ]] && ((opcion >= 1 && opcion <= ${#lista[@]})); then
    printf '%s' "${lista[$((opcion - 1))]}"
  else
    fail 'Opción no válida.'; return 1
  fi
}

elegir_zip(){
  local ordenados=()
  mapfile -t ordenados < <(for z in "$@"; do printf '%s\t%s\n' "$(clave_zip "$z")" "$z"; done | sort -r | cut -f2-)
  elegir_de_lista 'Paquetes encontrados (el más reciente primero):' "${ordenados[@]}"
}

# Carpeta (la de ruta mas corta) que contiene el programa: app.py y templates/base.html.
buscar_codigo(){
  local base="$1" f d mejor=''
  while IFS= read -r -d '' f; do
    d="$(dirname "$f")"
    es_programa "$d" || continue
    if [[ -z "$mejor" || ${#d} -lt ${#mejor} ]]; then mejor="$d"; fi
  done < <(find "$base" -maxdepth 5 -type f -name app.py -not -path '*/.venv/*' -not -path '*/venv/*' -not -path '*/.git/*' -print0 2>/dev/null)
  [[ -n "$mejor" ]] && printf '%s' "$mejor"
}

rutas_peligrosas(){ grep -qE '(^/|(^|/)\.\.(/|$)|^[A-Za-z]:)' <<< "$1"; }

# Descomprime un .zip de forma segura y devuelve la carpeta con el código.
extraer_zip(){
  local zip="$1" destino lista codigo
  lista="$(unzip -Z1 "$zip" 2>/dev/null)" || { fail "$(basename "$zip") no es un .zip válido."; return 1; }
  if rutas_peligrosas "$lista"; then fail "$(basename "$zip") contiene rutas peligrosas; no se usa."; return 1; fi
  destino="$(nuevo_temporal)"
  # unzip termina con 1 cuando solo hubo advertencias (p. ej. separadores «\»).
  unzip -q -o "$zip" -d "$destino" >&2; (( $? <= 1 )) || { fail "No se pudo descomprimir $(basename "$zip")."; return 1; }
  codigo="$(buscar_codigo "$destino")"
  [[ -n "$codigo" ]] || { fail "$(basename "$zip") no contiene Seshat Horario (app.py y templates/base.html)."; return 1; }
  printf '%s' "$codigo"
}

# --- Obtener el código: carpeta o GitHub ----------------------------------------
# Ambas imprimen por stdout "carpeta_del_código<TAB>descripción".
codigo_desde_carpeta(){
  local ruta zips=() zip codigo
  ruta="$(preguntar "Carpeta o .zip con Seshat Horario [$SCRIPT_DIR]: ")"
  ruta="${ruta:-$SCRIPT_DIR}"; ruta="${ruta%/}"
  if [[ -f "$ruta" && "$ruta" == *.zip ]]; then
    zip="$ruta"
  elif [[ -d "$ruta" ]]; then
    if es_programa "$ruta"; then printf '%s\t%s' "$ruta" "carpeta $ruta"; return 0; fi
    mapfile -t zips < <(find "$ruta" -maxdepth 3 -type f -name 'Seshat_Horario_v*.zip' 2>/dev/null)
    if ((${#zips[@]} == 0)); then
      codigo="$(buscar_codigo "$ruta")"
      [[ -n "$codigo" ]] || { fail "No se encontró Seshat Horario (Seshat_Horario_v*.zip o la carpeta del programa) en $ruta"; return 1; }
      printf '%s\t%s' "$codigo" "carpeta $codigo"; return 0
    fi
    zip="$(elegir_zip "${zips[@]}")" || return 1
  else
    fail "No existe: $ruta"; return 1
  fi
  info "Paquete: $(basename "$zip")"
  codigo="$(extraer_zip "$zip")" || return 1
  printf '%s\t%s' "$codigo" "$(basename "$zip")"
}

# Descarga solo la carpeta $REPO_CARPETA de github.com/llancor/seshat (rama main) con
# usuario y token. El token se entrega a git por GIT_ASKPASS: no queda en la URL, en el
# historial de la consola ni en disco, y se olvida al terminar.
codigo_desde_github(){
  local usuario='' token='' tmp repo origen zips=() zip codigo
  printf 'Repositorio: %s  (rama %s, carpeta %s)\n' "${REPO_URL%.git}" "$REPO_BRANCH" "$REPO_CARPETA" >&2
  while [[ -z "$usuario" ]]; do
    usuario="$(preguntar 'Usuario de GitHub: ')"
    usuario="${usuario//[[:space:]]/}"
  done
  while [[ -z "$token" ]]; do
    read -rsp 'Token de GitHub (no se muestra ni se guarda): ' token </dev/tty || return 1
    printf '\n' >&2
  done

  tmp="$(nuevo_temporal)"; repo="$tmp/repo"
  cat > "$tmp/askpass" <<'EOF'
#!/bin/sh
case "$1" in
  Username*) printf '%s\n' "$SESHAT_GIT_USUARIO" ;;
  *)         printf '%s\n' "$SESHAT_GIT_TOKEN" ;;
esac
EOF
  chmod 700 "$tmp/askpass"
  # Todas las llamadas a git de esta descarga usan el mismo usuario y token.
  git_github(){ GIT_ASKPASS="$tmp/askpass" GIT_TERMINAL_PROMPT=0 SESHAT_GIT_USUARIO="$usuario" SESHAT_GIT_TOKEN="$token" git "$@"; }

  info "Descargando $REPO_CARPETA desde GitHub..."
  # Se clona sin extraer archivos y después se saca solo la carpeta de Seshat Horario. No se usa
  # «clone --sparse»: en algunas versiones de git (la 2.25 de Ubuntu 20.04) falla con direcciones
  # https con «cannot change to 'https://...'».
  if ! git_github clone --quiet --depth 1 --filter=blob:none --no-checkout --branch "$REPO_BRANCH" "$REPO_URL" "$repo" >&2; then
    rm -f "$tmp/askpass"; token=''
    fail 'No se pudo descargar desde GitHub. Revisa:'
    fail '  - el usuario y el token (que no esté vencido),'
    fail "  - que el token tenga acceso a ${REPO_URL%.git} con permiso de lectura de contenido (Contents: Read, o «repo» en un token clásico)."
    return 1
  fi
  # Se limita la extracción a la carpeta. Con un git sin «sparse-checkout» se saca el repositorio entero.
  { git_github -C "$repo" sparse-checkout init --cone && git_github -C "$repo" sparse-checkout set "$REPO_CARPETA"; } >&2 \
    || aviso 'Este git no permite elegir una carpeta: se descargará el repositorio completo.'
  # Aquí se descargan los archivos, así que todavía hace falta el token.
  if ! git_github -C "$repo" checkout --quiet "$REPO_BRANCH" >&2; then
    rm -f "$tmp/askpass"; token=''
    fail 'Se conectó con GitHub, pero no se pudieron descargar los archivos. Vuelve a intentarlo.'
    return 1
  fi
  rm -f "$tmp/askpass"; token=''

  origen="$repo/$REPO_CARPETA"
  [[ -d "$origen" ]] || { fail "El repositorio no tiene la carpeta $REPO_CARPETA en la rama $REPO_BRANCH."
    fail "Sube ahí el .zip del paquete: ${REPO_URL%.git}/tree/$REPO_BRANCH/$REPO_CARPETA"; return 1; }
  mapfile -t zips < <(find "$origen" -type f -name 'Seshat_Horario_v*.zip' 2>/dev/null)
  if ((${#zips[@]})); then
    zip="$(elegir_zip "${zips[@]}")" || return 1
    info "Paquete: ${zip#"$repo"/}"
    codigo="$(extraer_zip "$zip")" || return 1
    printf '%s\t%s' "$codigo" "GitHub $(basename "$zip")"
  else
    codigo="$(buscar_codigo "$origen")"
    if [[ -z "$codigo" ]]; then
      fail "La conexión con GitHub funciona, pero en $REPO_CARPETA falta el paquete Seshat_Horario_v*.zip."
      printf 'Lo que hay ahora en esa carpeta:\n' >&2
      ( cd "$origen" && find . -type f | sed 's|^\./|    |' ) >&2
      fail "Sube el .zip (sin cambiarle el nombre) en: ${REPO_URL%.git}/tree/$REPO_BRANCH/$REPO_CARPETA"
      return 1
    fi
    info "Código: ${codigo#"$repo"/}"
    printf '%s\t%s' "$codigo" "GitHub ${REPO_URL%.git}/$REPO_CARPETA"
  fi
}

# --- Servicio ---------------------------------------------------------------------
escribir_servicio(){
  local puerto="$1"
  cat > "$UNIDAD" <<EOF
[Unit]
Description=Seshat Horario
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$USUARIO
Group=$USUARIO
WorkingDirectory=$APP_DIR
Environment=SESHAT_PUERTO=$puerto
Environment=SESHAT_SUPERVISADO=1
# Hora local del colegio, aunque el servidor esté en otra zona (igual que en Docker).
Environment=TZ=America/Santiago
EnvironmentFile=-$INTERNET
ExecStart=$VENV/bin/python $APP_DIR/app.py --red
Restart=on-failure
RestartSec=2
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
  printf 'PUERTO=%s\n' "$puerto" > "$CONFIG"
  systemctl daemon-reload
}

esperar_servicio(){
  local puerto="$1" i
  for i in $(seq 1 40); do
    curl -fs -o /dev/null --max-time 2 "http://127.0.0.1:$puerto/static/estilo.css" && return 0
    systemctl is-failed --quiet "$SERVICIO" && return 1
    sleep 1
  done
  return 1
}

arrancar_y_verificar(){
  local puerto="$1"
  systemctl enable "$SERVICIO" >/dev/null 2>&1
  systemctl restart "$SERVICIO"
  info 'Iniciando Seshat Horario...'
  if esperar_servicio "$puerto"; then ok 'Seshat Horario está funcionando.'; return 0; fi
  fail 'Seshat Horario no arrancó. Últimas líneas del registro:'
  journalctl -u "$SERVICIO" -n 20 --no-pager 2>/dev/null | sed 's/^/    /' >&2
  return 1
}

# El programa necesita Python 3.10 o superior.
python_sirve(){ "$1" -c 'import sys, venv, ensurepip; sys.exit(0 if sys.version_info >= (3, 10) else 1)' >/dev/null 2>&1; }

# Imprime un Python que sirva: el del sistema o, si es antiguo, uno propio descargado con «uv»
# en $PY_PROPIO. El Python del sistema no se modifica (Ubuntu depende de él).
obtener_python(){
  local tmp ruta
  if python_sirve python3; then command -v python3; return 0; fi
  info "El sistema trae $(python3 --version 2>&1): descargando Python $PY_VERSION para Seshat Horario (necesita internet)..."
  tmp="$(nuevo_temporal)"
  { python3 -m venv "$tmp/uv" && "$tmp/uv/bin/python" -m pip install --disable-pip-version-check --quiet --only-binary=:all: uv; } >&2     || { fail 'No se pudo preparar la descarga de Python (¿hay internet y está instalado python3-venv?).'; return 1; }
  uv_propio(){ UV_PYTHON_INSTALL_DIR="$PY_PROPIO" UV_PYTHON_BIN_DIR="$tmp/bin" UV_CACHE_DIR="$tmp/cache" "$tmp/uv/bin/uv" "$@"; }
  uv_propio python install "$PY_VERSION" >&2 || { fail "No se pudo descargar Python $PY_VERSION."; return 1; }
  ruta="$(uv_propio python find --no-project --python-preference only-managed "$PY_VERSION")"     || { fail "Se descargó Python $PY_VERSION, pero no se encontró en $PY_PROPIO."; return 1; }
  chmod -R a+rX "$PY_PROPIO"   # el usuario del servicio tiene que poder ejecutarlo
  python_sirve "$ruta" || { fail "El Python descargado no funciona: $ruta"; return 1; }
  printf '%s' "$ruta"
}

instalar_librerias(){
  local py
  # Un entorno que quedó con un Python antiguo o roto se vuelve a crear.
  if [[ -x "$VENV/bin/python" ]] && ! python_sirve "$VENV/bin/python"; then rm -rf -- "$VENV"; fi
  if [[ ! -x "$VENV/bin/python" ]]; then
    py="$(obtener_python)" || return 1
    info 'Creando el entorno de Python...'
    "$py" -m venv "$VENV" || { fail 'No se pudo crear el entorno (falta python3-venv: opción 1).'; return 1; }
  fi
  info 'Instalando librerías de requirements.txt (puede tardar unos minutos)...'
  "$VENV/bin/python" -m pip install --disable-pip-version-check --quiet -r "$APP_DIR/requirements.txt" >&2 \
    || { fail 'No se pudieron instalar las librerías (¿hay internet?).'; return 1; }
}

preparar_usuario_y_carpetas(){
  id "$USUARIO" >/dev/null 2>&1 || useradd --system --home-dir "$INSTALL_ROOT" --no-create-home --shell /usr/sbin/nologin "$USUARIO"
  mkdir -p "$APP_DIR" "$DATOS" "$RESPALDOS"
  chmod 755 "$INSTALL_ROOT"
  chmod 700 "$RESPALDOS"
}

# El programa es de root (el servicio solo lo lee); los datos son del usuario del servicio.
permisos_app(){ chown -R root:root "$APP_DIR"; chmod -R a+rX "$APP_DIR"; chown -R "$USUARIO:$USUARIO" "$DATOS"; chmod 750 "$DATOS"; }

# Orden de Python ejecutada como el servicio, dentro de la carpeta del programa.
como_servicio(){ ( cd "$APP_DIR" && runuser -u "$USUARIO" -- "$VENV/bin/python" -B "$@" ); }
contar_usuarios(){ como_servicio -c 'import sys; sys.path.insert(0, "."); import db; db.inicializar(); c = db.conectar(); print(c.execute("select count(*) from usuarios where rol = ?", ("admin",)).fetchone()[0])'; }
administrador(){
  instalado || { aviso 'Seshat Horario no está instalado.'; return 1; }
  como_servicio acceso.py </dev/tty
}

mostrar_acceso(){
  local puerto="$1" ip
  printf '\nAbre Seshat Horario en:\n  http://localhost:%s/\n' "$puerto"
  for ip in $(hostname -I 2>/dev/null); do [[ "$ip" == *:* ]] || printf '  http://%s:%s/\n' "$ip" "$puerto"; done
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
    aviso "El firewall (ufw) está activo. Para entrar desde otros equipos:  ufw allow $puerto/tcp"
  fi
}

# --- Acceso desde internet (Nginx Proxy Manager u otro proxy) ----------------------------
# Sin la IP del proxy, todas las visitas parecen venir de una sola persona.
avisar_sin_proxy(){
  [[ -n "$1" ]] && return 0
  aviso 'No indicaste la IP del proxy: los intentos fallidos de contraseña de todas las personas se contarán juntos,'
  aviso 'y alguien desde internet podría dejar bloqueado el ingreso por unos minutos. Vuelve a esta opción para indicarla.'
}

configurar_internet(){
  instalado || { aviso 'Seshat Horario no está instalado.'; return 1; }
  grep -q SESHAT_DOMINIO "$APP_DIR/app.py" || { fail 'El programa instalado es anterior: actualízalo primero (opción 4 o 5).'; return 1; }
  local dominio proxy actual_d actual_p
  actual_d="$(leer_env "$INTERNET" SESHAT_DOMINIO)"; actual_p="$(leer_env "$INTERNET" SESHAT_PROXY)"
  dominio="$(preguntar "Dominio público, p. ej. horario.midominio.cl [$actual_d] (- para quitar): ")"
  dominio="${dominio:-$actual_d}"; [[ "$dominio" == - ]] && dominio=''
  dominio="${dominio#http://}"; dominio="${dominio#https://}"; dominio="${dominio%%/*}"
  [[ "$dominio" =~ ^[A-Za-z0-9.,-]*$ ]] || { fail 'Dominio no válido.'; return 1; }
  proxy="$(preguntar "IP desde la que se conecta el proxy [$actual_p] (- para quitar): ")"
  proxy="${proxy:-$actual_p}"; [[ "$proxy" == - ]] && proxy=''
  [[ "$proxy" =~ ^[0-9a-fA-F.:,]*$ ]] || { fail 'IP no válida.'; return 1; }
  printf 'SESHAT_DOMINIO=%s\nSESHAT_PROXY=%s\n' "$dominio" "$proxy" > "$INTERNET"
  chmod 644 "$INTERNET"
  escribir_servicio "$(leer_puerto)"
  arrancar_y_verificar "$(leer_puerto)" || return 1
  if [[ -n "$dominio" ]]; then ok "Se admite https://$dominio (en el proxy activa SSL y «Force SSL»)."; avisar_sin_proxy "$proxy"
  else ok 'Sin dominio público.'; fi
}

# --- Respaldos (.tar.gz con programa + base de datos + puerto) ---------
copiar_base(){  # copia consistente aunque el programa la esté usando
  [[ -f "$1" ]] || return 0
  python3 - "$1" "$2" <<'EOF'
import sqlite3, sys
origen = sqlite3.connect(sys.argv[1]); destino = sqlite3.connect(sys.argv[2])
origen.backup(destino); destino.close(); origen.close()
EOF
}

# crear_respaldo MOTIVO [CARPETA]  -> imprime la ruta del .tar.gz
crear_respaldo(){
  local motivo="$1" carpeta="${2:-$RESPALDOS}" tmp archivo
  instalado || { fail 'Seshat Horario no está instalado: no hay nada que respaldar.'; return 1; }
  mkdir -p "$carpeta" || { fail "No se pudo crear $carpeta"; return 1; }
  tmp="$(nuevo_temporal)"
  mkdir -p "$tmp/seshat-horario/web" "$tmp/seshat-horario/datos"
  rsync -a "${EXCLUIR[@]}" "$APP_DIR/" "$tmp/seshat-horario/web/" || { fail 'No se pudo copiar el programa.'; return 1; }
  rsync -a --exclude "$BASE*" "$DATOS/" "$tmp/seshat-horario/datos/" || { fail 'No se pudieron copiar los datos.'; return 1; }
  copiar_base "$DATOS/$BASE" "$tmp/seshat-horario/datos/$BASE" || { fail 'No se pudo copiar la base de datos.'; return 1; }
  printf 'PUERTO=%s\n' "$(leer_puerto)" > "$tmp/seshat-horario/seshat.conf"
  printf 'Fecha: %s\nMotivo: %s\nEquipo: %s\n' "$(date '+%F %T')" "$motivo" "$(hostname)" > "$tmp/seshat-horario/info.txt"
  archivo="$carpeta/seshat-horario_${motivo}_$(date +%Y-%m-%d_%H%M%S).tar.gz"
  tar -czf "$archivo" -C "$tmp" seshat-horario || { fail 'No se pudo crear el respaldo.'; rm -f "$archivo"; return 1; }
  chmod 600 "$archivo"
  printf '%s' "$archivo"
}

# Extrae un respaldo de forma segura; imprime la carpeta seshat-horario extraída.
extraer_respaldo(){
  local archivo="$1" lista tmp
  lista="$(tar -tzf "$archivo" 2>/dev/null)" || { fail "$(basename "$archivo") no es un respaldo válido."; return 1; }
  if rutas_peligrosas "$lista"; then fail "$(basename "$archivo") contiene rutas peligrosas; no se usa."; return 1; fi
  grep -qx 'seshat-horario/web/app.py' <<< "$lista" || { fail "$(basename "$archivo") no es un respaldo de Seshat Horario."; return 1; }
  tmp="$(nuevo_temporal)"
  tar -xzf "$archivo" -C "$tmp" --no-same-owner || { fail 'No se pudo extraer el respaldo.'; return 1; }
  printf '%s' "$tmp/seshat-horario"
}

# reponer_datos ORIGEN DESTINO: deja la base de ORIGEN en DESTINO.
reponer_datos(){
  local origen="$1" destino="$2"
  [[ -f "$origen/$BASE" ]] || return 0
  mkdir -p "$destino"
  rm -f "$destino/$BASE" "$destino/$BASE-wal" "$destino/$BASE-shm" "$destino/$BASE-journal"
  cp -f "$origen/$BASE" "$destino/$BASE" || return 1
}

# aplicar_respaldo CARPETA [solo-programa]: deja la instalación como el respaldo.
aplicar_respaldo(){
  local carpeta="$1"
  rsync -a --delete "${EXCLUIR[@]}" "$carpeta/web/" "$APP_DIR/" || return 1
  [[ "${2:-}" == solo-programa ]] || reponer_datos "$carpeta/datos" "$DATOS" || return 1
  permisos_app
}

# Si una actualización falla, vuelve sola al programa anterior. Los datos no se tocan.
revertir_automatico(){
  local archivo="$1" puerto="$2" carpeta
  [[ -n "$archivo" && -f "$archivo" ]] || return 0
  aviso 'Volviendo automáticamente a la versión anterior...'
  systemctl stop "$SERVICIO" 2>/dev/null || true
  carpeta="$(extraer_respaldo "$archivo")" || { fail "Restaura a mano con la opción 13: $archivo"; return 1; }
  aplicar_respaldo "$carpeta" solo-programa
  "$VENV/bin/python" -m pip install --disable-pip-version-check --quiet -r "$APP_DIR/requirements.txt" >/dev/null 2>&1 || true
  if arrancar_y_verificar "$puerto"; then ok 'Se volvió a la versión anterior y está funcionando.'
  else fail "Tampoco arrancó la versión anterior. Revisa la opción 10 (registros)."; fi
}

# --- Instalar / actualizar ------------------------------------------------------------
# instalar_o_actualizar MODO(instalar|actualizar) ORIGEN(carpeta|github)
instalar_o_actualizar(){
  local modo="$1" fuente="$2" linea origen descripcion puerto respaldo='' usuarios
  if [[ "$modo" == instalar ]] && instalado; then
    aviso "Seshat Horario ya está instalado en $INSTALL_ROOT. Usa «Actualizar» (opciones 4 y 5)."; return 1
  fi
  if [[ "$modo" == actualizar ]] && ! instalado; then
    aviso 'Seshat Horario no está instalado todavía. Usa «Instalar» (opciones 2 y 3).'; return 1
  fi
  if [[ "$fuente" == github ]]; then faltan_dependencias git && return 1; else faltan_dependencias && return 1; fi

  if [[ "$fuente" == github ]]; then linea="$(codigo_desde_github)" || return 1
  else linea="$(codigo_desde_carpeta)" || return 1; fi
  origen="${linea%%$'\t'*}"; descripcion="${linea#*$'\t'}"
  es_programa "$origen" || { fail 'El origen no tiene app.py, templates/base.html y requirements.txt.'; return 1; }

  printf '\n' >&2
  if [[ "$modo" == instalar ]]; then
    info "Instalación NUEVA en $INSTALL_ROOT desde: $descripcion  (base de datos: SQLite)"
    puerto="$(preguntar "Puerto para Seshat Horario [$PUERTO_DEFECTO]: ")"; puerto="${puerto:-$PUERTO_DEFECTO}"
    puerto_valido "$puerto" && (( puerto >= 1024 )) || { fail 'Puerto no válido (usa uno entre 1024 y 65535).'; return 1; }
    if puerto_ocupado "$puerto"; then fail "El puerto $puerto ya está en uso por otro programa."; return 1; fi
  else
    puerto="$(leer_puerto)"
    info "ACTUALIZACIÓN (puerto $puerto) desde: $descripcion"
    info 'Antes se guarda un respaldo completo; los datos actuales se conservan.'
  fi
  confirmar '¿Continuar?' || { aviso 'Cancelado.'; return 1; }

  preparar_usuario_y_carpetas
  if [[ "$modo" == actualizar ]]; then
    respaldo="$(crear_respaldo antes-de-actualizar)" || { fail 'No se pudo respaldar. No se cambió nada.'; return 1; }
    ok "Respaldo: $respaldo"
    systemctl stop "$SERVICIO" 2>/dev/null || true
  fi

  info 'Copiando el programa...'
  rsync -a --delete "${EXCLUIR[@]}" "$origen/" "$APP_DIR/" || { fail 'No se pudo copiar el programa.'; revertir_automatico "$respaldo" "$puerto"; return 1; }
  permisos_app
  instalar_librerias || { revertir_automatico "$respaldo" "$puerto"; return 1; }
  chmod -R a+rX "$VENV"

  # El primer administrador se crea aquí: desde otro equipo la página no permite crearlo.
  usuarios="$(contar_usuarios)" || { fail 'El programa no pudo abrir la base de datos.'; revertir_automatico "$respaldo" "$puerto"; return 1; }
  if [[ "$usuarios" == 0 ]]; then
    info 'Crea la contraseña del panel de la página:'
    until administrador; do confirmar '¿Intentar de nuevo?' || { aviso 'Sin administrador: créalo luego con la opción del menú.'; break; }; done
  fi
  escribir_servicio "$puerto"
  arrancar_y_verificar "$puerto" || { revertir_automatico "$respaldo" "$puerto"; return 1; }
  mostrar_acceso "$puerto"
  if [[ "$modo" == instalar ]]; then
    aviso 'Para traer tus horarios de Windows usa la opción «Cargar datos de Windows».'
  fi
}

# --- Estado, servicio y registros --------------------------------------------------------
deb_resumen_estado(){
  if instalado; then
    if systemctl is-active --quiet "$SERVICIO"; then
      printf '%sEstado:%s instalado y %sfuncionando%s · puerto %s\n' "$C_GRIS" "$C_FIN" "$C_VERDE" "$C_FIN" "$(leer_puerto)"
    else
      printf '%sEstado:%s instalado, %sdetenido%s · puerto %s\n' "$C_GRIS" "$C_FIN" "$C_ROJO" "$C_FIN" "$(leer_puerto)"
    fi
  else
    printf '%sEstado:%s no instalado (%s)\n' "$C_GRIS" "$C_FIN" "$INSTALL_ROOT"
  fi
}

ver_estado(){
  deb_resumen_estado
  instalado || return 0
  local puerto http n
  puerto="$(leer_puerto)"
  http="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$puerto/" 2>/dev/null)"
  printf '\nCarpeta:          %s\n' "$INSTALL_ROOT"
  printf 'Respuesta web:    %s\n' "$([[ "$http" == 200 ]] && echo "OK (HTTP 200)" || echo "sin respuesta (HTTP ${http:-000})")"
  printf 'Arranque con el equipo: %s\n' "$(systemctl is-enabled "$SERVICIO" 2>/dev/null || echo no)"
  [[ -f "$DATOS/$BASE" ]] && printf 'Base de datos:    SQLite %s (%s)\n' "$DATOS/$BASE" "$(du -h "$DATOS/$BASE" | cut -f1)"
  printf 'Python:           %s\n' "$("$VENV/bin/python" --version 2>&1)"
  n="$(find "$RESPALDOS" -maxdepth 1 -name 'seshat-horario_*.tar.gz' 2>/dev/null | wc -l)"
  printf 'Respaldos:        %s en %s\n' "$n" "$RESPALDOS"
  mostrar_acceso "$puerto"
}

servicio(){
  local accion="$1"
  instalado || { aviso 'Seshat Horario no está instalado.'; return 1; }
  case "$accion" in
    start)   systemctl enable "$SERVICIO" >/dev/null 2>&1; arrancar_y_verificar "$(leer_puerto)" ;;
    restart) arrancar_y_verificar "$(leer_puerto)" ;;
    stop)    systemctl stop "$SERVICIO" && ok 'Seshat Horario detenido.' ;;
  esac
}

ver_registros(){
  instalado || { aviso 'Seshat Horario no está instalado.'; return 1; }
  journalctl -u "$SERVICIO" -n 60 --no-pager
}

cambiar_puerto(){
  instalado || { aviso 'Seshat Horario no está instalado.'; return 1; }
  local actual nuevo; actual="$(leer_puerto)"
  nuevo="$(preguntar "Puerto nuevo (actual $actual): ")"
  [[ -n "$nuevo" && "$nuevo" != "$actual" ]] || { aviso 'Sin cambios.'; return 0; }
  puerto_valido "$nuevo" || { fail 'Puerto no válido.'; return 1; }
  if puerto_ocupado "$nuevo"; then fail "El puerto $nuevo ya está en uso."; return 1; fi
  escribir_servicio "$nuevo"
  if arrancar_y_verificar "$nuevo"; then mostrar_acceso "$nuevo"
  else aviso "Volviendo al puerto $actual..."; escribir_servicio "$actual"; arrancar_y_verificar "$actual"; fi
}

# --- Respaldo manual / restaurar / desinstalar ---------------------------------------------
respaldo_manual(){
  instalado || { aviso 'Seshat Horario no está instalado.'; return 1; }
  local carpeta archivo
  carpeta="$(preguntar "Carpeta donde guardar el respaldo [$RESPALDOS]: ")"; carpeta="${carpeta:-$RESPALDOS}"
  archivo="$(crear_respaldo manual "$carpeta")" || return 1
  ok "Respaldo creado: $archivo ($(du -h "$archivo" | cut -f1))"
  printf '\nIncluye el programa, la base de datos (profesores, cursos, horarios, ajustes y contraseña) y el puerto.\n'
  printf 'Para reinstalar en otro equipo: copia este .tar.gz y este instalador, usa la\n'
  printf 'opción 1 y luego la 13. Guárdalo en un lugar seguro: contiene datos del colegio.\n'
}

restaurar_respaldo(){
  faltan_dependencias && return 1
  local lista=() archivo carpeta puerto actual='' p
  mapfile -t lista < <(find "$RESPALDOS" "$SCRIPT_DIR" -maxdepth 1 -type f -name 'seshat-horario_*.tar.gz' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | cut -f2-)
  if ((${#lista[@]})); then
    archivo="$(elegir_de_lista 'Respaldos encontrados (el más reciente primero):' "${lista[@]}")" || return 1
  else
    archivo="$(preguntar 'Ruta del respaldo (.tar.gz): ')"
  fi
  [[ -f "$archivo" ]] || { fail "No existe: $archivo"; return 1; }
  carpeta="$(extraer_respaldo "$archivo")" || return 1
  sed -n 's/^/  /p' "$carpeta/info.txt" 2>/dev/null >&2

  if instalado; then
    puerto="$(leer_puerto)"
    aviso 'Se reemplazarán el código Y la base de datos actuales por los del respaldo.'
    aviso 'Lo registrado después de ese respaldo se pierde (antes se guarda un respaldo del estado actual).'
    [[ "$(preguntar 'Escribe RESTAURAR para continuar: ')" == RESTAURAR ]] || { aviso 'Cancelado.'; return 1; }
    actual="$(crear_respaldo antes-de-restaurar)" || { fail 'No se pudo respaldar el estado actual. No se cambió nada.'; return 1; }
    ok "Estado actual guardado en: $actual"
    systemctl stop "$SERVICIO" 2>/dev/null || true
  else
    p="$(sed -n 's/^PUERTO=\([0-9]\+\)$/\1/p' "$carpeta/seshat.conf" 2>/dev/null | head -n1)"
    puerto="$(preguntar "Reinstalación desde el respaldo. Puerto [${p:-$PUERTO_DEFECTO}]: ")"; puerto="${puerto:-${p:-$PUERTO_DEFECTO}}"
    puerto_valido "$puerto" || { fail 'Puerto no válido.'; return 1; }
    if puerto_ocupado "$puerto"; then fail "El puerto $puerto ya está en uso por otro programa."; return 1; fi
    confirmar '¿Continuar?' || { aviso 'Cancelado.'; return 1; }
  fi

  preparar_usuario_y_carpetas
  aplicar_respaldo "$carpeta" || { fail 'No se pudo copiar el respaldo.'; revertir_automatico "$actual" "$puerto"; return 1; }
  instalar_librerias || { revertir_automatico "$actual" "$puerto"; return 1; }
  chmod -R a+rX "$VENV"
  escribir_servicio "$puerto"
  arrancar_y_verificar "$puerto" || { revertir_automatico "$actual" "$puerto"; return 1; }
  ok "Restaurado desde $(basename "$archivo")."
  mostrar_acceso "$puerto"
}

desinstalar(){
  instalado || [[ -f "$UNIDAD" ]] || { aviso 'Seshat Horario no está instalado.'; return 1; }
  local final=''
  aviso "Se eliminará Seshat Horario: servicio, $INSTALL_ROOT (código y base de datos) y el usuario $USUARIO."
  if instalado && confirmar '¿Guardar antes un respaldo final? (recomendado)'; then
    final="$(crear_respaldo antes-de-desinstalar)" || { fail 'No se pudo crear el respaldo final. No se eliminó nada.'; return 1; }
    ok "Respaldo final: $final"
  fi
  [[ "$(preguntar 'Escribe ELIMINAR SESHAT para continuar: ')" == 'ELIMINAR SESHAT' ]] || { aviso 'Cancelado.'; return 1; }
  systemctl disable --now "$SERVICIO" >/dev/null 2>&1 || true
  rm -f "$UNIDAD"; systemctl daemon-reload
  rm -rf -- "$INSTALL_ROOT"
  id "$USUARIO" >/dev/null 2>&1 && userdel "$USUARIO" >/dev/null 2>&1
  ok 'Seshat Horario desinstalado.'
  if [[ -d "$RESPALDOS" ]]; then
    printf 'Los respaldos se conservan en %s (sirven para reinstalar con la opción 13).\n' "$RESPALDOS"
    if confirmar '¿Borrar también TODOS los respaldos? (no se puede deshacer)'; then
      rm -rf -- "$RESPALDOS"; ok 'Respaldos eliminados.'
    fi
  fi
}

# --- Datos traídos desde Windows ------------------------------------------------------
# Acepta el horario_para_subir.zip (web\preparar_subida.py), una carpeta con
# horario.db, o esa carpeta dentro de otra llamada datos/. Imprime la carpeta.
buscar_datos(){
  local ruta zip_lista tmp hallada
  ruta="$(preguntar "Carpeta datos o horario_para_subir.zip [$SCRIPT_DIR]: ")"; ruta="${ruta:-$SCRIPT_DIR}"; ruta="${ruta%/}"
  if [[ -f "$ruta" && "$ruta" == *.zip ]]; then
    zip_lista="$(unzip -Z1 "$ruta" 2>/dev/null)" || { fail 'No es un .zip válido.'; return 1; }
    if rutas_peligrosas "$zip_lista"; then fail 'El .zip contiene rutas peligrosas; no se usa.'; return 1; fi
    tmp="$(nuevo_temporal)"
    unzip -q -o "$ruta" -d "$tmp" >&2; (( $? <= 1 )) || { fail 'No se pudo descomprimir.'; return 1; }
    ruta="$tmp"
  fi
  [[ -d "$ruta" ]] || { fail "No existe: $ruta"; return 1; }
  hallada="$(find "$ruta" -maxdepth 3 -type f -name "$BASE" 2>/dev/null | head -n1)"
  [[ -n "$hallada" ]] || { fail "No se encontró $BASE en $ruta"; return 1; }
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); assert c.execute("pragma quick_check").fetchone()[0]=="ok"; print(c.execute("select count(*) from profesores").fetchone()[0], "profesores en el archivo", file=sys.stderr)' "$hallada" \
    || { fail 'La base de datos está dañada o no es de Seshat Horario.'; return 1; }
  dirname "$hallada"
}

cargar_datos(){
  instalado || { aviso 'Instala Seshat Horario antes de cargar datos.'; return 1; }
  faltan_dependencias && return 1
  local origen respaldo
  origen="$(buscar_datos)" || return 1
  aviso 'Los horarios, ajustes y la contraseña actuales se REEMPLAZAN por los del archivo.'
  [[ "$(preguntar 'Escribe REEMPLAZAR para continuar: ')" == REEMPLAZAR ]] || { aviso 'Cancelado.'; return 1; }
  respaldo="$(crear_respaldo antes-de-cargar-datos)" || { fail 'No se pudo respaldar. No se cambió nada.'; return 1; }
  ok "Respaldo: $respaldo"
  systemctl stop "$SERVICIO" 2>/dev/null || true
  reponer_datos "$origen" "$DATOS" || { fail "No se pudieron copiar. Restaura $respaldo"; return 1; }
  permisos_app
  if [[ "$(contar_usuarios)" == 0 ]]; then info 'El archivo no trae contraseña del panel: créala.'; administrador; fi
  arrancar_y_verificar "$(leer_puerto)" && ok 'Datos cargados.'
}

# --- Configuración de Docker (seshat.env) ----------------------------------------------
# leer_env ARCHIVO CLAVE [defecto]
leer_env(){ local v; v="$(sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n1)"; printf '%s' "${v:-${3:-}}"; }

# escribir_env ARCHIVO CLAVE VALOR  (crea el archivo si no existe; solo root puede leerlo)
escribir_env(){
  local f="$1" k="$2" v="$3"
  mkdir -p "$(dirname "$f")"; touch "$f"; chmod 600 "$f"
  grep -v "^$k=" "$f" > "$f.tmp" 2>/dev/null || true
  printf '%s=%s\n' "$k" "$v" >> "$f.tmp"
  mv -f "$f.tmp" "$f"; chmod 600 "$f"
}

# --- Estado ----------------------------------------------------------------------------
docker_instalado(){ [[ -f "$ROOT_DOCKER/docker-compose.yml" ]]; }

dc(){   # docker compose (plugin) o docker-compose (clásico)
  if docker compose version >/dev/null 2>&1; then docker compose "$@"
  else docker-compose "$@"; fi
}
docker_disponible(){ command -v docker >/dev/null 2>&1 && { docker compose version >/dev/null 2>&1 || command -v docker-compose >/dev/null 2>&1; }; }

resumen_general(){
  local n=0
  if instalado; then
    printf '%sNormal (Debian):%s instalado, servicio %s, puerto %s\n' "$C_GRIS" "$C_FIN" "$(systemctl is-active "$SERVICIO" 2>/dev/null || echo detenido)" "$(leer_puerto)"
  else printf '%sNormal (Debian):%s no instalado\n' "$C_GRIS" "$C_FIN"; fi
  if docker_instalado; then
    docker_disponible && n="$(cd "$ROOT_DOCKER" && dc ps -q 2>/dev/null | wc -l)"
    printf '%sDocker:%s instalado, contenedores activos: %s, puerto %s\n' "$C_GRIS" "$C_FIN" "$n" "$(leer_env "$ROOT_DOCKER/seshat.env" PUERTO "$PUERTO_DEFECTO")"
  else printf '%sDocker:%s no instalado\n' "$C_GRIS" "$C_FIN"; fi
  printf '%sBase de datos:%s SQLite\n' "$C_GRIS" "$C_FIN"
}

# El código se obtiene con las mismas funciones que la instalación normal
# (carpeta, .zip o GitHub); imprime la carpeta del programa.
obtener_codigo(){
  local fuente linea
  printf '1) Desde una carpeta o .zip\n2) Desde GitHub (pide usuario y token)\n' >&2
  fuente="$(preguntar 'Origen del código [1]: ')"; fuente="${fuente:-1}"
  if [[ "$fuente" == 2 ]]; then
    command -v git >/dev/null 2>&1 || { fail 'Falta git (apt-get install git).'; return 1; }
    linea="$(codigo_desde_github)" || return 1
  else
    linea="$(codigo_desde_carpeta)" || return 1
  fi
  printf '%s' "${linea%%$'\t'*}"
}

# --- Instalación con Docker ---------------------------------------------------------------
# Opción «Instalar dependencias (Docker)»: instala Docker, compose y las herramientas que usa
# la instalación. La salida de apt va a un registro (sin barras de progreso) para que, si algo
# falla, se vea el motivo en vez de quedar la pantalla cortada.
docker_dependencias(){
  local log="$SESION_TMP/apt-docker.log" paquetes_compose
  info 'Instalando dependencias de Docker (puede tardar unos minutos)...'
  # Cada paso muestra su avance en pantalla (sangrado) y lo guarda también en $log.
  # --force-confdef/--force-confold: ante un conffile modificado o borrado (p. ej. containerd
  # config.toml) dpkg decide solo y conserva lo actual, en vez de preguntar sin stdin y fallar.
  paso_apt(){ DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Progress-Fancy=0 \
      -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@" </dev/null 2>&1 \
      | tee -a "$log" | sed -u 's/^/    /' >&2; }

  info '[1/4] Actualizando la lista de paquetes (apt-get update)...'
  if ! paso_apt update; then
    aviso 'apt-get update dio errores (repositorio caído o reloj del sistema desfasado: revisa «date»); se intenta seguir.'
  fi
  # Repara instalaciones interrumpidas (paquetes «not fully installed») antes de continuar.
  DEBIAN_FRONTEND=noninteractive dpkg --force-confdef --force-confold --configure -a </dev/null 2>&1 \
    | tee -a "$log" | sed -u 's/^/    /' >&2 || true

  # 1) Docker y las herramientas, SIN compose: así un problema de compose no bloquea lo demás.
  # apparmor: Docker lo usa para aislar los contenedores; sin «apparmor_parser» no puede crearlos.
  info '[2/4] Instalando Docker y herramientas (docker.io, apparmor, rsync, curl, ca-certificates, git)...'
  if ! paso_apt -y install docker.io apparmor rsync curl ca-certificates git; then
    fail 'No se pudo instalar Docker (ver el detalle arriba).'
    return 1
  fi
  if [[ -d /sys/kernel/security/apparmor ]] && ! command -v apparmor_parser >/dev/null 2>&1; then
    fail 'AppArmor está activo pero falta apparmor_parser. Instala el paquete «apparmor» y reintenta.'
    return 1
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true
  if docker info >/dev/null 2>&1; then ok "Docker listo: $(docker --version 2>/dev/null)"
  else fail 'Docker se instaló pero el servicio no responde (revisa: systemctl status docker).'; return 1; fi

  # 2) Compose por apt, del más nuevo al más antiguo (el primero que se pueda instalar).
  info '[3/4] Instalando docker compose (por apt)...'
  if ! docker_disponible; then
    for paquetes_compose in docker-compose-v2 docker-compose-plugin docker-compose; do
      if ! apt-cache show "$paquetes_compose" >/dev/null 2>&1; then
        info "    $paquetes_compose: no existe en los repositorios, se salta."; continue
      fi
      info "    Probando el paquete $paquetes_compose..."
      if paso_apt -y install "$paquetes_compose" && docker_disponible; then ok "compose instalado con $paquetes_compose."; break; fi
      aviso "No se pudo con $paquetes_compose (dependencias rotas en los repositorios)."
    done
  fi
  # 3) Alternativa: el plugin oficial de compose v2 (binario de github.com/docker/compose).
  if ! docker_disponible; then
    info '[4/4] Alternativa: descargar el plugin oficial de compose (docker/compose en GitHub)...'
    compose_binario || return 1
  else
    info '[4/4] No hace falta la descarga alternativa.'
  fi
  if docker_disponible; then ok "Compose listo: $(dc version --short 2>/dev/null || dc --version 2>/dev/null | head -n1)"
  else fail 'No quedó disponible docker compose.'; return 1; fi
}

# Descarga el plugin «docker compose» v2 desde las publicaciones oficiales de GitHub y verifica su
# suma SHA-256 antes de instalarlo en /usr/local/lib/docker/cli-plugins/.
compose_binario(){
  local arq url destino="/usr/local/lib/docker/cli-plugins/docker-compose" tmp esperado real
  case "$(uname -m)" in
    x86_64) arq=x86_64 ;; aarch64|arm64) arq=aarch64 ;; armv7l) arq=armv7 ;;
    *) fail "Arquitectura no soportada para la descarga: $(uname -m)"; return 1 ;;
  esac
  url="https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$arq"
  printf 'Se descargará: %s\n' "$url" >&2
  confirmar '¿Descargar e instalar?' || { aviso 'Cancelado.'; return 1; }
  tmp="$SESION_TMP/docker-compose"
  info 'Descargando (barra de progreso)...'
  curl -fL --progress-bar --max-time 300 -o "$tmp" "$url" || { fail 'No se pudo descargar (¿hay internet y acceso a github.com?).'; return 1; }
  info 'Verificando la suma SHA-256...'
  esperado="$(curl -fsSL --max-time 60 "$url.sha256" 2>/dev/null | awk '{print $1}' | head -n1)"
  real="$(sha256sum "$tmp" | awk '{print $1}')"
  if [[ -z "$esperado" || "$esperado" != "$real" ]]; then
    fail 'La suma SHA-256 no coincide (o no se pudo obtener). No se instaló.'; return 1
  fi
  mkdir -p "$(dirname "$destino")" && install -m 0755 "$tmp" "$destino" || { fail 'No se pudo instalar el plugin.'; return 1; }
  ok 'Plugin de compose instalado y verificado.'
}

escribir_archivos_docker(){   # escribir_archivos_docker PUERTO
  local puerto="$1"
  cat > "$ROOT_DOCKER/Dockerfile" <<'EOF'
FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app/web
COPY web/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY web/ .
# La página corre con un usuario sin privilegios (UID_DOCKER), no como root.
USER 10001:10001
CMD ["sh", "-c", "SESHAT_PUERTO=${PUERTO:-5002} exec python app.py --red"]
EOF
  cat > "$ROOT_DOCKER/docker-compose.yml" <<'EOF'
# Seshat Horario con Docker. Los datos quedan en ./datos (se respaldan copiando esa carpeta).
# network_mode: host => la página responde a las direcciones de red de este equipo.
# El puerto se cambia en seshat.env (PUERTO).
services:
  seshat:
    build: .
    container_name: seshat-horario
    restart: unless-stopped
    network_mode: host
    env_file: seshat.env
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    environment:
      - TZ=America/Santiago   # hora local del colegio
    volumes:
      - ./datos:/app/datos
EOF
  printf '%s\n' 'datos/' '*.pyc' '__pycache__/' > "$ROOT_DOCKER/.dockerignore"
  escribir_env "$ROOT_DOCKER/seshat.env" PUERTO "$puerto"
}

copiar_codigo_docker(){   # copiar_codigo_docker CARPETA
  mkdir -p "$ROOT_DOCKER/web" "$ROOT_DOCKER/datos"
  rsync -a --delete "${EXCLUIR[@]}" "$1/" "$ROOT_DOCKER/web/"
}

# Opción «Acceso desde internet»: dominio público (Nginx Proxy Manager u otro proxy con https)
# en seshat.env. «docker compose up -d» recrea el contenedor para que lea el cambio
# («restart» no vuelve a leer seshat.env).
docker_internet(){
  docker_instalado || { aviso 'Docker no está instalado.'; return 1; }
  local env="$ROOT_DOCKER/seshat.env" dominio proxy actual_d actual_p
  actual_d="$(leer_env "$env" SESHAT_DOMINIO)"; actual_p="$(leer_env "$env" SESHAT_PROXY)"
  dominio="$(preguntar "Dominio público, p. ej. horario.midominio.cl [$actual_d] (- para quitar): ")"
  dominio="${dominio:-$actual_d}"; [[ "$dominio" == - ]] && dominio=''
  dominio="${dominio#http://}"; dominio="${dominio#https://}"; dominio="${dominio%%/*}"
  [[ "$dominio" =~ ^[A-Za-z0-9.,-]*$ ]] || { fail 'Dominio no válido.'; return 1; }
  proxy="$(preguntar "IP desde la que se conecta el proxy [$actual_p] (- para quitar): ")"
  proxy="${proxy:-$actual_p}"; [[ "$proxy" == - ]] && proxy=''
  [[ "$proxy" =~ ^[0-9a-fA-F.:,]*$ ]] || { fail 'IP no válida.'; return 1; }
  escribir_env "$env" SESHAT_DOMINIO "$dominio"
  escribir_env "$env" SESHAT_PROXY "$proxy"
  (cd "$ROOT_DOCKER" && dc up -d --force-recreate) || return 1
  esperar_docker "$(leer_env "$env" PUERTO "$PUERTO_DEFECTO")" || return 1
  if [[ -n "$dominio" ]]; then ok "Se admite https://$dominio (en el proxy activa SSL y «Force SSL»)."; avisar_sin_proxy "$proxy"
  else ok 'Sin dominio público.'; fi
}

docker_administrador(){
  docker_instalado || { aviso 'Docker no está instalado.'; return 1; }
  (cd "$ROOT_DOCKER" && dc exec seshat python acceso.py </dev/tty)
}

docker_cargar_datos(){
  docker_instalado || { aviso 'Instala con Docker antes de cargar datos.'; return 1; }
  local origen respaldo
  origen="$(buscar_datos)" || return 1
  aviso 'Los horarios, ajustes y la contraseña actuales se REEMPLAZAN por los del archivo.'
  [[ "$(preguntar 'Escribe REEMPLAZAR para continuar: ')" == REEMPLAZAR ]] || { aviso 'Cancelado.'; return 1; }
  (cd "$ROOT_DOCKER" && dc stop >/dev/null 2>&1)
  respaldo="$(docker_respaldo antes-de-cargar-datos)" || { fail 'No se pudo respaldar. No se cambió nada.'; (cd "$ROOT_DOCKER" && dc start >/dev/null 2>&1); return 1; }
  ok "Respaldo: $respaldo"
  { reponer_datos "$origen" "$ROOT_DOCKER/datos" && datos_docker_propios; } || { fail "No se pudieron copiar. Respaldo: $respaldo"; return 1; }
  (cd "$ROOT_DOCKER" && dc up -d) && esperar_docker "$(leer_env "$ROOT_DOCKER/seshat.env" PUERTO "$PUERTO_DEFECTO")" && ok 'Datos cargados.'
}

esperar_docker(){   # esperar_docker PUERTO
  local i
  for i in $(seq 1 60); do
    curl -fs -o /dev/null --max-time 2 "http://127.0.0.1:$1/static/estilo.css" && return 0
    sleep 1
  done
  return 1
}

docker_instalar_o_actualizar(){   # docker_instalar_o_actualizar instalar|actualizar
  local modo="$1" codigo puerto respaldo
  if [[ "$modo" == instalar ]] && docker_instalado; then aviso 'Docker ya está instalado. Usa «Actualizar».'; return 1; fi
  if [[ "$modo" == actualizar ]] && ! docker_instalado; then aviso 'Docker no está instalado todavía.'; return 1; fi
  if ! docker_disponible || ! docker info >/dev/null 2>&1 || ! command -v rsync >/dev/null 2>&1; then
    fail 'Faltan las dependencias de Docker. Primero usa la opción «Instalar dependencias (Docker)» del menú.'
    return 1
  fi
  codigo="$(obtener_codigo)" || return 1

  if [[ "$modo" == instalar ]]; then
    puerto="$(preguntar "Puerto [$PUERTO_DEFECTO]: ")"; puerto="${puerto:-$PUERTO_DEFECTO}"
    puerto_docker_valido "$puerto" || { fail 'Puerto no válido: con Docker usa uno entre 1024 y 65535.'; return 1; }
    if puerto_ocupado "$puerto"; then fail "El puerto $puerto ya está en uso."; return 1; fi
    confirmar "Instalar en $ROOT_DOCKER con el programa de $codigo (base de datos: SQLite). ¿Continuar?" || return 1
    mkdir -p "$ROOT_DOCKER"
  else
    puerto="$(leer_env "$ROOT_DOCKER/seshat.env" PUERTO "$PUERTO_DEFECTO")"
    puerto_docker_valido "$puerto" || { fail "El puerto $puerto ya no sirve con Docker: cámbialo antes por uno entre 1024 y 65535."; return 1; }
    confirmar "Actualizar (puerto $puerto) con el código de $codigo. La base de datos se conserva. ¿Continuar?" || return 1
    respaldo="$(docker_respaldo antes-actualizacion)" || { fail 'No se pudo respaldar. No se cambió nada.'; return 1; }
    ok "Respaldo: $respaldo"
    (cd "$ROOT_DOCKER" && dc down >/dev/null 2>&1)
  fi
  copiar_codigo_docker "$codigo" || { fail 'No se pudo copiar el código.'; return 1; }
  escribir_archivos_docker "$puerto"
  datos_docker_propios || { fail 'No se pudieron ajustar los permisos de la carpeta datos.'; return 1; }
  info 'Construyendo y levantando el contenedor (la primera vez tarda unos minutos)...'
  if (cd "$ROOT_DOCKER" && dc up -d --build) && esperar_docker "$puerto"; then
    ok "Seshat Horario con Docker está funcionando: http://$(hostname -I 2>/dev/null | awk '{print $1}'):$puerto"
    if [[ "$modo" == instalar ]]; then info 'Crea la contraseña del panel de la página:'; docker_administrador || aviso 'Créalo luego con la opción del menú.'; fi
  else
    fail 'No se pudo construir o arrancar el contenedor (el motivo está en las líneas de arriba).'
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx seshat-horario; then
      info 'Últimas líneas del registro del contenedor:'; (cd "$ROOT_DOCKER" && dc logs --tail 20) >&2
    fi
    aviso 'Si ves «apparmor_parser not found», usa la opción «Instalar dependencias (Docker)» y reintenta.'
    aviso 'Si este equipo es un contenedor LXC (por ejemplo Proxmox/TurnKey), activa «nesting» en sus opciones.'
    return 1
  fi
}

docker_respaldo(){   # imprime la ruta del respaldo de ./datos y el código
  local destino="${1:-manual}" dir="${SESHAT_RESPALDOS_DOCKER:-/var/backups/seshat-horario-docker}" archivo
  mkdir -p "$dir"
  archivo="$dir/seshat-horario-docker_${destino}_$(date +%Y-%m-%d_%H%M%S).tar.gz"
  tar -czf "$archivo" -C "$ROOT_DOCKER" datos web seshat.env 2>/dev/null || return 1
  chmod 600 "$archivo"; printf '%s' "$archivo"
}

docker_accion(){   # docker_accion start|stop|restart|logs|ps
  docker_instalado || { aviso 'Docker no está instalado.'; return 1; }
  case "$1" in
    logs) (cd "$ROOT_DOCKER" && dc logs --tail 100 -f) ;;
    ps)   (cd "$ROOT_DOCKER" && dc ps) ;;
    *)    (cd "$ROOT_DOCKER" && dc "$1") ;;
  esac
}

docker_cambiar_puerto(){
  docker_instalado || { aviso 'Docker no está instalado.'; return 1; }
  local actual nuevo; actual="$(leer_env "$ROOT_DOCKER/seshat.env" PUERTO "$PUERTO_DEFECTO")"
  nuevo="$(preguntar "Puerto nuevo (actual $actual): ")"
  [[ -n "$nuevo" && "$nuevo" != "$actual" ]] || { aviso 'Sin cambios.'; return 0; }
  puerto_docker_valido "$nuevo" || { fail 'Puerto no válido: con Docker usa uno entre 1024 y 65535.'; return 1; }
  if puerto_ocupado "$nuevo"; then fail "El puerto $nuevo ya está en uso."; return 1; fi
  escribir_env "$ROOT_DOCKER/seshat.env" PUERTO "$nuevo"
  (cd "$ROOT_DOCKER" && dc up -d) && esperar_docker "$nuevo" && ok "Ahora en el puerto $nuevo." || fail 'No arrancó con el puerto nuevo.'
}

docker_desinstalar(){
  docker_instalado || { aviso 'Docker no está instalado.'; return 1; }
  aviso "Se eliminará el contenedor, la imagen y $ROOT_DOCKER (programa Y datos)."
  if confirmar '¿Guardar antes un respaldo final? (recomendado)'; then
    local r; r="$(docker_respaldo antes-de-desinstalar)" || { fail 'No se pudo respaldar. No se eliminó nada.'; return 1; }
    ok "Respaldo final: $r"
  fi
  [[ "$(preguntar 'Escribe DESINSTALAR para continuar: ')" == DESINSTALAR ]] || { aviso 'Cancelado.'; return 1; }
  (cd "$ROOT_DOCKER" && dc down --rmi local >/dev/null 2>&1)
  rm -rf -- "$ROOT_DOCKER"; ok 'Docker desinstalado.'
}

# --- Menús ---------------------------------------------------------------------------------
menu_debian(){
while true; do
  clear 2>/dev/null || true
  printf '%s\n' "${C_CIAN}Seshat Horario · Instalación normal (Debian)${C_FIN}"
  deb_resumen_estado
  printf '\n%sInstalación%s\n' "$C_GRIS" "$C_FIN"
  opcion_menu 1  'Instalar dependencias'
  opcion_menu 2  'Instalar desde la carpeta (código o .zip)'
  opcion_menu 3  'Instalar desde GitHub'
  opcion_menu 4  'Actualizar desde la carpeta (código o .zip)'
  opcion_menu 5  'Actualizar desde GitHub'
  printf '%sServicio%s\n' "$C_GRIS" "$C_FIN"
  opcion_menu 6  'Ver estado'
  opcion_menu 7  'Iniciar'
  opcion_menu 8  'Detener'
  opcion_menu 9  'Reiniciar'
  opcion_menu 10 'Ver registros'
  opcion_menu 11 'Cambiar puerto'
  printf '%sRespaldos%s\n' "$C_GRIS" "$C_FIN"
  opcion_menu 12 'Crear respaldo completo (código + base de datos)'
  opcion_menu 13 'Restaurar respaldo / reinstalar desde respaldo'
  opcion_menu 14 'Desinstalar'
  printf '%sDatos y contraseña%s\n' "$C_GRIS" "$C_FIN"
  opcion_menu 15 'Cargar datos de Windows (horario.db)'
  opcion_menu 16 'Crear o recuperar el administrador'
  printf '%sInternet%s\n' "$C_GRIS" "$C_FIN"
  opcion_menu 17 'Dominio público (Nginx Proxy Manager)'
  opcion_menu 0  'Salir'
  printf '\n'
  read -rp 'Opción: ' opcion </dev/tty || break
  printf '\n'
  case "$opcion" in
    1)  instalar_dependencias ;;
    2)  instalar_o_actualizar instalar carpeta ;;
    3)  instalar_o_actualizar instalar github ;;
    4)  instalar_o_actualizar actualizar carpeta ;;
    5)  instalar_o_actualizar actualizar github ;;
    6)  ver_estado ;;
    7)  servicio start ;;
    8)  servicio stop ;;
    9)  servicio restart ;;
    10) ver_registros ;;
    11) cambiar_puerto ;;
    12) respaldo_manual ;;
    13) restaurar_respaldo ;;
    14) desinstalar ;;
    15) cargar_datos ;;
    16) administrador ;;
    17) configurar_internet ;;
    0|q|Q) break ;;
    *) continue ;;
  esac
  vaciar_temporales
  printf '\n'; pausa
done
}

menu_docker(){
  while true; do
    clear 2>/dev/null || true
    printf '%s\n' "${C_CIAN}Seshat Horario · Instalación con Docker${C_FIN}"
    resumen_general
    printf '\n'
    printf '%sPrimero%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 1 'Instalar dependencias (Docker, compose, git, rsync)'
    printf '%sInstalación%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 2 'Instalar con Docker'
    opcion_menu 3 'Actualizar'
    printf '%sServicio y respaldos%s\n' "$C_GRIS" "$C_FIN"
    opcion_menu 4 'Iniciar'
    opcion_menu 5 'Detener'
    opcion_menu 6 'Reiniciar'
    opcion_menu 7 'Ver registros (Ctrl+C para salir)'
    opcion_menu 8 'Cambiar puerto'
    opcion_menu 9 'Crear respaldo'
    opcion_menu 10 'Desinstalar'
    opcion_menu 11 'Cargar datos de Windows (horario.db)'
    opcion_menu 12 'Crear o recuperar el administrador'
    opcion_menu 13 'Acceso desde internet (dominio y proxy)'
    opcion_menu 0 'Volver'
    printf '\n'
    read -rp 'Opción: ' opcion </dev/tty || break
    printf '\n'
    case "$opcion" in
      1) docker_dependencias ;;
      2) docker_instalar_o_actualizar instalar ;;
      3) docker_instalar_o_actualizar actualizar ;;
      4) docker_accion start ;;
      5) docker_accion stop ;;
      6) docker_accion restart ;;
      7) docker_accion logs ;;
      8) docker_cambiar_puerto ;;
      9) if docker_instalado; then r="$(docker_respaldo manual)" && ok "Respaldo: $r" || fail 'No se pudo crear el respaldo.'; else aviso 'Docker no está instalado.'; fi ;;
      10) docker_desinstalar ;;
      11) docker_cargar_datos ;;
      12) docker_administrador ;;
      13) docker_internet ;;
      0|q|Q) break ;;
      *) continue ;;
    esac
    vaciar_temporales
    printf '\n'; pausa
  done
}

while true; do
  clear 2>/dev/null || true
  printf '%s\n' "${C_CIAN}Seshat Horario · Instalador v$VERSION_INSTALADOR${C_FIN}"
  resumen_general
  printf '\n'
  opcion_menu 1 'Instalación normal (Python + servicio en Debian)'
  opcion_menu 2 'Instalación con Docker'
  opcion_menu 0 'Salir'
  printf '\n'
  read -rp 'Opción: ' principal </dev/tty || break
  printf '\n'
  case "$principal" in
    1) menu_debian ;;
    2) menu_docker ;;
    0|q|Q) break ;;
    *) continue ;;
  esac
done
