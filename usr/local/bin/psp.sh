#!/bin/bash

directory=$(dirname "$2" | cut -d "/" -f2)
roms_config_directory_davpsp="/$directory/psp/davpsp"

if [[ $1 == "davpsp" ]]; then
  mkdir -p "$roms_config_directory_davpsp"
  rm -f "/home/ark/.config/davpsp"
  ln -s "$roms_config_directory_davpsp" "/home/ark/.config/davpsp"
  echo "VAR=davpsp" > /home/ark/.config/KILLIT
  sudo systemctl restart killer_daemon.service
  if [[ "$(free -m | awk '/^Mem:/{print $2}')" -lt "1900" ]]; then
    if [[ -z "$(zramctl)" ]]; then
      printf "Enabling zram.  Please wait...\n" >> /dev/tty1
      sudo modprobe zram num_devices=1
      echo lz4 | sudo tee /sys/block/zram0/comp_algorithm
      echo 1G | sudo tee /sys/block/zram0/disksize
      sudo mkswap /dev/zram0
      sudo swapon /dev/zram0 -p 5
      printf "Launching davpsp emulation now" >> /dev/tty1
    fi
  fi
  rm -f /dev/shm/DAVPSP_ID
  /opt/davpsp/davpsp --fullscreen "$2"
  sudo systemctl stop killer_daemon.service
else
  if [[ ! -d "/$directory/psp/PSP" ]]; then
    mkdir /$directory/psp/PSP
  fi
  if [[ ! -d "/$directory/psp/PSP/SAVEDATA" ]]; then
    mkdir /$directory/psp/PSP/SAVEDATA
  fi
  if [[ ! -d "/$directory/psp/SAVEDATA" ]]; then
    mkdir /$directory/psp/SAVEDATA
  fi
  /usr/local/bin/watchpsp.sh $directory &
  /usr/local/bin/retroarch -L /home/ark/.config/retroarch/cores/ppsspp_libretro.so "$2"
  sudo kill -9 $(pidof watchpsp.sh)
fi
