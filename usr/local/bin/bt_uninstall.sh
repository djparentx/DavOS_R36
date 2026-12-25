#!/bin/bash
# bt_uninstall.sh - remove BT config/services. Keeps packages and paired devices.
if [ "$(id -u)" -ne 0 ]; then
    exec sudo -- "$0" "$@"
fi

ARK_UID=$(id -u ark)
INSTALLED_FLAG="/home/ark/.bt_manager_installed_v5"
BT_OFF_FLAG="/home/ark/.bt_manager_off"
ES_CONF="/home/ark/.emulationstation/es_settings.cfg"

# -- Force audio back to internal speaker ---
/usr/local/bin/bt_disable.sh audio-internal
sleep 0.1

# --- Stop and Disable Services ---
for svc in bt-volume-monitor.service bt-sink-switch.service reset-alsa.service pulseaudio.service bluetooth.service; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
        timeout 3 systemctl stop "$svc" 2>/dev/null
        systemctl kill -s SIGKILL "$svc" 2>/dev/null
    fi
    if systemctl is-enabled --quiet "$svc" 2>/dev/null; then
        systemctl disable "$svc" 2>/dev/null
    fi
done

# --- Remove Installed Files ---
FILES_TO_REMOVE=(
    "/usr/local/bin/bt-volume-monitor.sh"
    "/usr/local/bin/bt-sink-switch.sh"
    "/usr/local/bin/reset-alsa.sh"
    "/etc/systemd/system/pulseaudio.service"
    "/etc/systemd/system/bt-volume-monitor.service"
    "/etc/systemd/system/bt-sink-switch.service"
    "/etc/systemd/system/reset-alsa.service"
    "/etc/udev/rules.d/99-input-event3.rules"
    "/etc/pulse/default.pa"
    "/etc/pulse/daemon.conf"
    "/etc/pulse/client.conf.d/90-bt-manager.conf"
    "/etc/systemd/system/bluetooth.service.d/90-bt-manager.conf"
    "$BT_OFF_FLAG"
    "$INSTALLED_FLAG"
)

for f in "${FILES_TO_REMOVE[@]}"; do
    if [ -f "$f" ]; then
        rm -f "$f"
    fi
done

rm -rf /home/ark/.config/pulse/ 2>/dev/null || true
rm -rf /run/user/${ARK_UID}/pulse/ 2>/dev/null || true
cp /home/ark/.asoundrcbak /home/ark/.asoundrc 2>/dev/null || true
[ -s /var/cache/bt-manager/speaker_volume ] && amixer -c 0 -q sset Playback "$(head -n1 /var/cache/bt-manager/speaker_volume)" >/dev/null 2>&1
rm -rf /var/cache/bt-manager 2>/dev/null || true
if [ -f "$ES_CONF" ]; then
    sed -i '/<string name="AudioCard" value="hw:0" \/>/d' "$ES_CONF"
    chown ark:ark "$ES_CONF"
fi
sed -i '/autospawn = yes/d' /etc/pulse/client.conf 2>/dev/null || true
sed -i '/PULSE_SERVER/d' /etc/environment 2>/dev/null || true
sed -i '/XDG_RUNTIME_DIR/d' /etc/environment 2>/dev/null || true
systemctl --global unmask pulseaudio.socket pulseaudio.service 2>/dev/null || true
rmdir /etc/systemd/system/bluetooth.service.d 2>/dev/null || true
udevadm control --reload-rules

# --- Restore /etc/bluetooth/main.conf ---
if [ -f "/etc/bluetooth/main.conf" ]; then
    cat <<'EOF' > /etc/bluetooth/main.conf
[Policy]
AutoEnable=false
EOF
fi

# --- Restore /etc/pulse/system.pa ---
if [ -f "/etc/pulse/system.pa" ]; then
    cat <<'EOF' > /etc/pulse/system.pa
### Automatically restore the volume of streams and devices
load-module module-device-restore
load-module module-stream-restore
load-module module-card-restore

### Automatically augment property information from .desktop files
load-module module-augment-properties

### Should be after module-*-restore but before module-*-detect
load-module module-switch-on-port-available

### Load audio drivers statically
load-module module-udev-detect

### Use the static hardware detection module (for systems without udev support)
# load-module module-detect

### Automatically restore the default sink/source when changed by the user
load-module module-default-device-restore

### Automatically move streams to the default sink if the sink they are
### connected to dies, similar for sources
load-module module-rescue-streams

### Make sure we always have a sink around, even if it is a null sink.
load-module module-always-sink

### Honour intended role device property
load-module module-intended-roles

### Automatically suspend sinks/sources that become idle for too long
load-module module-suspend-on-idle

### Enable positioned event sounds
load-module module-position-event-sounds

### Cork music/video streams when a phone stream is active
load-module module-role-cork

### Modules to allow autoloading of filters (such as echo cancellation)
### on demand. module-filter-heuristics tries to determine what filters
### make sense, module-filter-apply does the heavy-lifting of loading
### temporary modules with appropriate arguments and doing the switch.
load-module module-filter-heuristics
load-module module-filter-apply
EOF
fi

# --- Restore bluetooth.service ---
BT_SERVICE="/lib/systemd/system/bluetooth.service"
if [ -f "$BT_SERVICE" ]; then
    REAL_BT_PATH=$(find /usr -name bluetoothd -type f -executable | head -n 1)
    if [ -n "$REAL_BT_PATH" ]; then
        if grep -q "\-\-noplugin=sap" "$BT_SERVICE"; then
            sed -i "s|^ExecStart=.*--noplugin=sap.*|ExecStart=$REAL_BT_PATH -d|" "$BT_SERVICE"
        fi
    fi
fi

# --- Restore RetroArch Audio Driver ---
RA_CONFIGS=(
    "/home/ark/.config/retroarch/retroarch.cfg"
    "/home/ark/.config/retroarch32/retroarch.cfg"
)

for conf in "${RA_CONFIGS[@]}"; do
    if [ -f "$conf" ]; then
        if grep -q '^audio_driver = "sdl2"' "$conf"; then
            sed -i 's/^audio_driver = "sdl2"/audio_driver = "alsa"/' "$conf"
        fi
    fi
done

# --- Stop keeping /run/user/ark mounted from boot ---
loginctl disable-linger ark 2>/dev/null || true

# --- Reload systemd ---
systemctl daemon-reload
exit 0