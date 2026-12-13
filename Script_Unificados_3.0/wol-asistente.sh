#!/usr/bin/env bash
# wol-asistente.sh - Asistente interactivo para programar el encendido de equipos
# por Wake-on-LAN usando cron. No se queda colgado: todas las esperas tienen
# límite de tiempo, las preguntas tienen número máximo de intentos y Ctrl+D cancela.
#
# Uso:  bash wol-asistente.sh

set -u

MAX_TRIES=3
MARK="# wol-task:"
BASE_DIR="${HOME}/.local/share/wol-tareas"

# Colores (solo si la salida es una terminal)
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""
fi

die()  { printf '%sERROR:%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }
warn() { printf '%sAVISO:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }

# Limpia la pantalla al cambiar de menú
limpiar() { [[ -t 1 ]] && printf '\033[H\033[2J\033[3J'; return 0; }

# Título de sección
titulo() { echo "${C_BOLD}${C_CYAN}=== $* ===${C_RESET}"; }

# Muestra el resultado y espera Enter antes de volver al menú
pausa() {
  echo
  read -r -p "${C_DIM}Pulsa Enter para volver al menú...${C_RESET}" _ || true
}

# ---------- Entrada ----------
# ask "Pregunta" [defecto]  -> deja la respuesta en ANS
ask() {
  local prompt="$1" def="${2:-}" resp
  if ! read -r -p "$prompt${def:+ [$def]}: " resp; then
    echo
    die "Entrada cerrada. Cancelado."
  fi
  ANS="${resp:-$def}"
}

# ask_valid "Pregunta" defecto validador "mensaje de error"
ask_valid() {
  local i
  for (( i=1; i<=MAX_TRIES; i++ )); do
    ask "$1" "$2"
    if "$3" "$ANS"; then
      return 0
    fi
    warn "$4 (intento $i de $MAX_TRIES)"
  done
  die "Demasiados intentos inválidos. Cancelado."
}

# ask_yn "Pregunta" -> devuelve 0 si la respuesta es sí
ask_yn() {
  local i
  for (( i=1; i<=MAX_TRIES; i++ )); do
    ask "$1 (s/n)" "n"
    case "${ANS,,}" in
      s|si|sí|y|yes) return 0 ;;
      n|no)          return 1 ;;
      *) warn "Responde s o n." ;;
    esac
  done
  return 1
}

# ---------- Validadores ----------
es_nombre()  { [[ "$1" =~ ^[A-Za-z0-9_-]{1,32}$ ]]; }
es_mac()     { [[ "$1" =~ ^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$ ]]; }
es_hora()    { [[ "$1" =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]]; }
es_minutos() { [[ "$1" =~ ^[0-9]{1,2}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 59 )); }
es_horas()   { [[ "$1" =~ ^[0-9]{1,2}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 23 )); }
es_ip() {
  local -a o
  local x
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -ra o <<< "$1"
  for x in "${o[@]}"; do
    (( 10#$x <= 255 )) || return 1
  done
}
es_cron() {
  local -a f
  read -ra f <<< "$1"
  (( ${#f[@]} == 5 ))
}

# ---------- Comprobaciones ----------
WOL_CMD=""
detectar_wol() {
  local t
  for t in wakeonlan wol; do
    if command -v "$t" >/dev/null 2>&1; then
      WOL_CMD="$(command -v "$t")"
      return 0
    fi
  done
  return 1
}

comprobar_dependencias() {
  command -v crontab >/dev/null 2>&1 || die "No encuentro 'crontab'. Instálalo (p. ej. sudo apt install cron)."
  command -v ping >/dev/null 2>&1 || die "No encuentro 'ping' (en Debian/Ubuntu: iputils-ping)."

  if ! detectar_wol; then
    warn "No hay ninguna herramienta Wake-on-LAN instalada (wakeonlan o wol)."
    if command -v apt-get >/dev/null 2>&1 && ask_yn "¿Instalar wakeonlan ahora con apt (pedirá sudo)?"; then
      sudo apt-get install -y wakeonlan || die "No se pudo instalar wakeonlan."
      detectar_wol || die "wakeonlan se instaló pero no aparece en el PATH."
    else
      die "Instala wakeonlan o wol y vuelve a ejecutar el asistente."
    fi
  fi

  if command -v systemctl >/dev/null 2>&1 \
     && ! systemctl is-enabled --quiet cron 2>/dev/null \
     && ! systemctl is-enabled --quiet crond 2>/dev/null; then
    warn "El servicio cron no parece habilitado al arranque. Para que las tareas sobrevivan reinicios: sudo systemctl enable --now cron"
  fi
}

# ---------- Crear tarea ----------
crear_tarea() {
  local i op h m NAME MAC IP BCAST DESC CRON_EXPR BOOT WRAPPER LOG_FILE CRON_LINE BOOT_LINE tmp

  ask_valid "Nombre del equipo (sin espacios, p. ej. pc-oficina)" "" es_nombre "Usa solo letras, números, _ o -, máximo 32"
  NAME="$ANS"
  ask_valid "Dirección MAC (AA:BB:CC:DD:EE:FF)" "" es_mac "MAC no válida"
  MAC="$ANS"
  ask_valid "IP local del equipo (p. ej. 192.168.1.50)" "" es_ip "IP no válida"
  IP="$ANS"
  ask_valid "Dirección de broadcast de tu red" "255.255.255.255" es_ip "IP no válida"
  BCAST="$ANS"
  ask "Descripción de la tarea (opcional)" "Encendido automático de $NAME"
  DESC="$ANS"

  echo
  echo "¿Cada cuánto quieres ejecutarlo?"
  echo "  1) Cada N minutos"
  echo "  2) Cada N horas"
  echo "  3) Todos los días a una hora fija"
  echo "  4) Expresión cron personalizada"
  op=""
  for (( i=1; i<=MAX_TRIES; i++ )); do
    ask "Opción (1-4)" "3"
    case "$ANS" in
      1|2|3|4) op="$ANS"; break ;;
      *) warn "Elige 1, 2, 3 o 4." ;;
    esac
  done
  [[ -n "$op" ]] || die "Demasiados intentos. Cancelado."

  case "$op" in
    1)
      ask_valid "Cada cuántos minutos (1-59)" "30" es_minutos "Debe ser un número entre 1 y 59"
      CRON_EXPR="*/$((10#$ANS)) * * * *"
      ;;
    2)
      ask_valid "Cada cuántas horas (1-23)" "1" es_horas "Debe ser un número entre 1 y 23"
      CRON_EXPR="0 */$((10#$ANS)) * * *"
      ;;
    3)
      ask_valid "Hora de encendido (HH:MM, 24 h)" "08:00" es_hora "Formato HH:MM, p. ej. 08:00"
      h=$((10#${ANS%:*}))
      m=$((10#${ANS#*:}))
      CRON_EXPR="$m $h * * *"
      ;;
    4)
      ask_valid "Expresión cron de 5 campos (p. ej. 0 8 * * 1-5)" "" es_cron "Deben ser exactamente 5 campos"
      CRON_EXPR="$ANS"
      ;;
  esac

  BOOT="n"
  if ask_yn "¿Encender también al arrancar Linux?"; then
    BOOT="s"
  fi

  WRAPPER="$BASE_DIR/$NAME.sh"
  LOG_FILE="$BASE_DIR/$NAME.log"
  CRON_LINE="$CRON_EXPR \"$WRAPPER\" ${MARK}${NAME}"
  BOOT_LINE="@reboot sleep 60 && \"$WRAPPER\" ${MARK}${NAME}"

  echo
  echo "Resumen:"
  echo "  Equipo:        $NAME (MAC $MAC, IP $IP, broadcast $BCAST)"
  echo "  Descripción:   $DESC"
  echo "  Programación:  $CRON_EXPR"
  if [[ "$BOOT" == "s" ]]; then
    echo "  Al arrancar:   sí (espera 60 s para que la red esté lista)"
  fi
  echo "  Permanencia:   queda en crontab hasta que la elimines con este asistente"
  echo
  if ! ask_yn "¿Guardar la tarea?"; then
    echo "Cancelado. No se guardó nada."
    return
  fi

  # 1) Script de apoyo: solo envía el paquete si el equipo NO responde al ping
  mkdir -p "$BASE_DIR" || die "No pude crear $BASE_DIR"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Tarea WoL: %s\n' "$DESC"
    printf 'NAME=%q\nMAC=%q\nIP=%q\nBCAST=%q\nWOLCMD=%q\nLOG=%q\n' \
      "$NAME" "$MAC" "$IP" "$BCAST" "$WOL_CMD" "$LOG_FILE"
    cat <<'BODY'
ts() { date '+%F %T'; }

# 1) Si el equipo ya responde, no hace falta encenderlo
if timeout 5 ping -c 1 -W 2 "$IP" >/dev/null 2>&1; then
  echo "$(ts) [$NAME] ya está encendido ($IP responde)." >> "$LOG"
  exit 0
fi

# 2) Enviar el paquete mágico, con límite de tiempo para no quedar colgado
if timeout 15 "$WOLCMD" -i "$BCAST" "$MAC" >> "$LOG" 2>&1; then
  echo "$(ts) [$NAME] paquete Wake-on-LAN enviado a $MAC." >> "$LOG"
else
  echo "$(ts) [$NAME] ERROR al enviar el paquete (revisa la herramienta, la red o la MAC)." >> "$LOG"
fi
exit 0
BODY
  } > "$WRAPPER" || die "No pude escribir $WRAPPER"
  chmod 700 "$WRAPPER"

  # 2) Instalar en crontab, reemplazando una tarea previa con el mismo nombre
  tmp="$(mktemp)" || die "No pude crear un archivo temporal."
  {
    crontab -l 2>/dev/null | grep -vF "${MARK}${NAME}"
    echo "$CRON_LINE"
    if [[ "$BOOT" == "s" ]]; then
      echo "$BOOT_LINE"
    fi
  } > "$tmp"
  if ! crontab "$tmp"; then
    rm -f "$tmp"
    die "No pude instalar la tarea en crontab."
  fi
  rm -f "$tmp"

  echo
  echo "Tarea '$NAME' guardada."
  echo "  Script: $WRAPPER"
  echo "  Log:    $LOG_FILE"

  if ask_yn "¿Probar ahora el envío? (no envía nada si el equipo ya responde)"; then
    "$WRAPPER"
    echo "Última línea del log:"
    tail -n 1 "$LOG_FILE" 2>/dev/null || true
  fi
}

# ---------- Gestión cron ----------
BACKUP_DIR="$BASE_DIR/backups"
declare -a CRON_LINES=()
IDX=""

cron_leer() {  # carga el crontab actual en CRON_LINES
  mapfile -t CRON_LINES < <(crontab -l 2>/dev/null)
}

cron_guardar() {  # escribe CRON_LINES como nuevo crontab
  local tmp
  tmp="$(mktemp)" || die "No pude crear un archivo temporal."
  if (( ${#CRON_LINES[@]} > 0 )); then
    printf '%s\n' "${CRON_LINES[@]}" > "$tmp"
  else
    : > "$tmp"
  fi
  if ! crontab "$tmp"; then
    rm -f "$tmp"
    die "No pude escribir el crontab."
  fi
  rm -f "$tmp"
}

cron_backup() {  # copia de seguridad del crontab actual
  local f
  mkdir -p "$BACKUP_DIR" || die "No pude crear $BACKUP_DIR"
  f="$BACKUP_DIR/crontab-$(date +%Y%m%d-%H%M%S).bak"
  crontab -l > "$f" 2>/dev/null || : > "$f"
  echo "Copia de seguridad guardada: $f"
}

cron_listar() {
  local i found=0
  cron_leer
  echo "Tareas de cron:"
  for i in "${!CRON_LINES[@]}"; do
    [[ -n "${CRON_LINES[$i]}" ]] || continue
    printf '%3d) %s\n' $((i + 1)) "${CRON_LINES[$i]}"
    found=1
  done
  (( found )) || echo "  (no hay tareas)"
}

cron_elegir() {  # pide el número de una línea y deja su índice en IDX
  local k
  cron_leer
  if (( ${#CRON_LINES[@]} == 0 )); then
    warn "No hay tareas en cron."
    return 1
  fi
  for (( k=1; k<=MAX_TRIES; k++ )); do
    ask "Número de la línea" ""
    if [[ "$ANS" =~ ^[0-9]+$ ]] && (( 10#$ANS >= 1 && 10#$ANS <= ${#CRON_LINES[@]} )) \
       && [[ -n "${CRON_LINES[$((10#$ANS - 1))]}" ]]; then
      IDX=$((10#$ANS - 1))
      return 0
    fi
    warn "Número no válido (intento $k de $MAX_TRIES)."
  done
  warn "Demasiados intentos. Cancelado."
  return 1
}

cron_editar() {
  cron_listar
  cron_elegir || return
  echo "Línea actual: ${CRON_LINES[$IDX]}"
  echo "Edita la línea abajo (flechas para moverte, Enter para guardar):"
  local nueva
  if ! read -e -r -i "${CRON_LINES[$IDX]}" -p "> " nueva; then
    echo
    warn "Entrada cerrada. Cancelado."
    return
  fi
  local -a f=()
  if [[ "$nueva" != @* ]]; then
    read -ra f <<< "$nueva"
    if (( ${#f[@]} < 6 )); then
      warn "Una tarea necesita 5 campos de programación y el comando. No se cambió nada."
      return
    fi
  fi
  if [[ "$nueva" == "${CRON_LINES[$IDX]}" ]]; then
    echo "Sin cambios."
    return
  fi
  cron_backup
  CRON_LINES[$IDX]="$nueva"
  cron_guardar
  echo "Tarea actualizada."
}

cron_eliminar() {
  cron_listar
  cron_elegir || return
  echo "Se eliminará: ${CRON_LINES[$IDX]}"
  if ! ask_yn "¿Confirmar eliminación?"; then
    echo "Cancelado."
    return
  fi
  cron_backup
  unset "CRON_LINES[$IDX]"
  cron_guardar
  echo "Tarea eliminada. Si fue un error, usa la opción Restaurar."
}

cron_restaurar() {
  local -a copias=()
  local i k IDX_C=""
  mkdir -p "$BACKUP_DIR"
  mapfile -t copias < <(ls -1r "$BACKUP_DIR"/crontab-*.bak 2>/dev/null)
  if (( ${#copias[@]} == 0 )); then
    warn "No hay copias de seguridad."
    return
  fi
  echo "Copias disponibles (la más reciente primero):"
  for i in "${!copias[@]}"; do
    printf '%3d) %s\n' $((i + 1)) "$(basename "${copias[$i]}")"
  done
  for (( k=1; k<=MAX_TRIES; k++ )); do
    ask "Número de la copia a restaurar" "1"
    if [[ "$ANS" =~ ^[0-9]+$ ]] && (( 10#$ANS >= 1 && 10#$ANS <= ${#copias[@]} )); then
      IDX_C=$((10#$ANS - 1))
      break
    fi
    warn "Número no válido."
  done
  [[ -n "$IDX_C" ]] || { warn "Cancelado."; return; }
  if ! ask_yn "¿Reemplazar el crontab actual por $(basename "${copias[$IDX_C]}")?"; then
    echo "Cancelado."
    return
  fi
  cron_backup
  if ! crontab "${copias[$IDX_C]}"; then
    die "No pude restaurar la copia."
  fi
  echo "Copia restaurada. (El estado anterior quedó guardado como copia.)"
}

gestion_cron() {
  while true; do
    limpiar
    titulo "Gestión cron"
    echo "  ${C_GREEN}1)${C_RESET} Listar tareas"
    echo "  ${C_GREEN}2)${C_RESET} Editar una tarea"
    echo "  ${C_GREEN}3)${C_RESET} Eliminar una tarea ${C_DIM}(crea copia de seguridad antes)${C_RESET}"
    echo "  ${C_GREEN}4)${C_RESET} Restaurar una copia de seguridad"
    echo "  ${C_GREEN}5)${C_RESET} Volver"
    echo
    ask "Elige una opción" "1"
    case "$ANS" in
      1) cron_listar; pausa ;;
      2) cron_editar; pausa ;;
      3) cron_eliminar; pausa ;;
      4) cron_restaurar; pausa ;;
      5) return ;;
      *) warn "Opción no válida."; pausa ;;
    esac
  done
}

# ---------- Wake-on-LAN en ESTE equipo (el que se va a encender) ----------
as_root() { if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi; }

ethtool_campo() {  # ethtool_campo IF "Campo"  -> valor, p. ej. "Wake-on" o "Supports Wake-on"
  ethtool "$1" 2>/dev/null | sed -n "s/^[[:space:]]*$2:[[:space:]]*//p"
}

es_cableada() {  # 0 si es una tarjeta Ethernet física (no lo, ni inalámbrica, ni virtual)
  local ifc="$1"
  [[ "$ifc" != lo ]] || return 1
  [[ -d "/sys/class/net/$ifc/wireless" || -d "/sys/class/net/$ifc/phy80211" ]] && return 1
  [[ -e "/sys/class/net/$ifc/device" ]]
}

configurar_wol() {
  local -a ifaces=()
  local i k n idx IF MAC IPS sup wol_now tmp SVC ETHTOOL_BIN

  if ! command -v ethtool >/dev/null 2>&1; then
    warn "Falta 'ethtool', necesario para activar Wake-on-LAN."
    if command -v apt-get >/dev/null 2>&1 && ask_yn "¿Instalar ethtool ahora con apt (pedirá sudo)?"; then
      as_root apt-get install -y ethtool || die "No se pudo instalar ethtool."
    else
      die "Instala ethtool y vuelve a intentarlo."
    fi
  fi
  ETHTOOL_BIN="$(command -v ethtool)"

  for i in /sys/class/net/*; do
    i="${i##*/}"
    es_cableada "$i" && ifaces+=("$i")
  done
  (( ${#ifaces[@]} > 0 )) || die "No encuentro tarjetas de red cableadas en este equipo."

  echo
  echo "Tarjetas de red cableadas:"
  n=0
  for i in "${ifaces[@]}"; do
    n=$((n + 1))
    sup="$(ethtool_campo "$i" "Supports Wake-on")"
    wol_now="$(ethtool_campo "$i" "Wake-on")"
    printf '  %d) %s  MAC %s  WoL actual: %s  soporta: %s\n' \
      "$n" "$i" "$(cat "/sys/class/net/$i/address")" "${wol_now:-?}" "${sup:-?}"
  done

  idx=""
  for (( k=1; k<=MAX_TRIES; k++ )); do
    ask "Elige el número de la tarjeta (1-${#ifaces[@]})" "1"
    if [[ "$ANS" =~ ^[0-9]+$ ]] && (( 10#$ANS >= 1 && 10#$ANS <= ${#ifaces[@]} )); then
      idx=$((10#$ANS - 1))
      break
    fi
    warn "Número fuera de rango."
  done
  [[ -n "$idx" ]] || die "Demasiados intentos. Cancelado."
  IF="${ifaces[$idx]}"

  MAC="$(cat "/sys/class/net/$IF/address")"
  IPS="$(ip -4 -o addr show dev "$IF" 2>/dev/null | awk '{print $4}' | paste -sd, -)"

  sup="$(ethtool_campo "$IF" "Supports Wake-on")"
  if [[ "$sup" != *g* ]]; then
    warn "Esta tarjeta no soporta Magic Packet (g). Revisa si la BIOS/UEFI tiene WoL activo o usa otra tarjeta."
    ask_yn "¿Intentar de todos modos?" || return
  fi

  as_root ethtool -s "$IF" wol g || die "No pude activar WoL en $IF (revisa sudo o el driver)."
  echo "WoL activado en $IF: $(ethtool_campo "$IF" "Wake-on")"

  if ask_yn "¿Hacerlo permanente (se aplica en cada arranque con un servicio systemd)?"; then
    command -v systemctl >/dev/null 2>&1 || die "Sin systemd no puedo crear el servicio. Alternativa: línea @reboot en cron."
    SVC="wol-${IF}.service"
    tmp="$(mktemp)" || die "No pude crear un archivo temporal."
    cat > "$tmp" <<EOF
[Unit]
Description=Wake-on-LAN (magic packet) en $IF
Wants=network-pre.target
After=network-pre.target
Before=network.target

[Service]
Type=oneshot
ExecStart=$ETHTOOL_BIN -s $IF wol g
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    as_root install -m 644 "$tmp" "/etc/systemd/system/$SVC" || { rm -f "$tmp"; die "No pude escribir el servicio."; }
    rm -f "$tmp"
    as_root systemctl daemon-reload
    as_root systemctl enable --now "$SVC" || die "No pude habilitar $SVC."
    echo "Servicio $SVC habilitado: WoL se aplicará en cada arranque."
  fi

  echo
  echo "Datos para crear la tarea desde el otro equipo (opción 1):"
  echo "  MAC: $MAC"
  echo "  IP:  ${IPS:-(sin IP asignada)}"
}

quitar_wol_permanente() {
  local SVC IF
  ask_valid "Nombre de la tarjeta (p. ej. enp3s0)" "" es_nombre "Nombre no válido"
  IF="$ANS"
  SVC="wol-${IF}.service"
  if [[ ! -f "/etc/systemd/system/$SVC" ]]; then
    warn "No existe el servicio $SVC."
    return
  fi
  as_root systemctl disable --now "$SVC" || warn "No pude detener $SVC."
  as_root rm -f "/etc/systemd/system/$SVC"
  as_root systemctl daemon-reload
  echo "Servicio $SVC eliminado."
}

# ---------- Herramientas necesarias ----------
instalar_si_falta() {  # instalar_si_falta PAQUETE COMANDO
  local pkg="$1" cmd="$2"
  command -v "$cmd" >/dev/null 2>&1 && return 0
  warn "Falta '$cmd' (paquete $pkg)."
  if command -v apt-get >/dev/null 2>&1 && ask_yn "¿Instalar $pkg ahora con apt (pedirá sudo)?"; then
    as_root apt-get install -y "$pkg" || die "No se pudo instalar $pkg."
    command -v "$cmd" >/dev/null 2>&1 || die "$pkg se instaló pero '$cmd' no aparece."
    echo "$pkg instalado."
  else
    warn "Sin $pkg no se puede usar esta opción."
    return 1
  fi
}

# ---------- Estado de Wake-on-LAN en este equipo ----------
estado_wol() {
  local -a ifaces=()
  local i wol habil activo estado_wol_txt svc

  if ! command -v ethtool >/dev/null 2>&1; then
    warn "ethtool no está instalado. Usa la opción 'Configurar Wake-on-LAN' para instalarlo."
    return
  fi

  for i in /sys/class/net/*; do
    i="${i##*/}"
    es_cableada "$i" && ifaces+=("$i")
  done
  if (( ${#ifaces[@]} == 0 )); then
    warn "No hay tarjetas de red cableadas en este equipo."
    return
  fi

  for i in "${ifaces[@]}"; do
    svc="wol-${i}.service"
    wol="$(ethtool_campo "$i" "Wake-on")"

    if [[ "$wol" == *g* ]]; then
      estado_wol_txt="${C_GREEN}ACTIVO${C_RESET}"
    else
      estado_wol_txt="${C_RED}INACTIVO${C_RESET}"
    fi

    habil=""
    activo=""
    if command -v systemctl >/dev/null 2>&1; then
      habil="$(systemctl is-enabled "$svc" 2>/dev/null)"
      activo="$(systemctl is-active "$svc" 2>/dev/null)"
    fi
    [[ -n "$habil" ]] || habil="no configurado"

    echo "${C_BOLD}$i${C_RESET}  (MAC $(cat "/sys/class/net/$i/address"))"
    echo "  Wake-on-LAN ahora:       $estado_wol_txt  (valor: ${wol:-?})"
    if [[ "$habil" == "enabled" ]]; then
      echo "  Arranque con Linux:      ${C_GREEN}SÍ${C_RESET}  (servicio $svc habilitado)"
    else
      echo "  Arranque con Linux:      ${C_RED}NO${C_RESET}  (servicio $svc: $habil)"
    fi
    echo "  Servicio en ejecución:   ${activo:-no disponible}"
    echo
  done
}

# ---------- Principal ----------
main() {
  instalar_si_falta ethtool ethtool || true
  while true; do
    limpiar
    titulo "Asistente Wake-on-LAN"
    echo "  ${C_GREEN}1)${C_RESET} Crear tarea de encendido ${C_DIM}(en el equipo que enciende)${C_RESET}"
    echo "  ${C_GREEN}2)${C_RESET} Configurar Wake-on-LAN en ESTE equipo ${C_DIM}(el que se va a encender)${C_RESET}"
    echo "  ${C_GREEN}3)${C_RESET} Ver estado de Wake-on-LAN ${C_DIM}(activo y arranque con Linux)${C_RESET}"
    echo "  ${C_GREEN}4)${C_RESET} Quitar el servicio WoL permanente de una tarjeta"
    echo "  ${C_GREEN}5)${C_RESET} Gestión cron ${C_DIM}(listar, editar, eliminar, restaurar)${C_RESET}"
    echo "  ${C_GREEN}6)${C_RESET} Salir"
    echo
    ask "Elige una opción" "1"
    case "$ANS" in
      1) comprobar_dependencias; crear_tarea; pausa ;;
      2) configurar_wol; pausa ;;
      3) estado_wol; pausa ;;
      4) quitar_wol_permanente; pausa ;;
      5) gestion_cron ;;
      6) exit 0 ;;
      *) warn "Opción no válida."; pausa ;;
    esac
  done
}

main "$@"
