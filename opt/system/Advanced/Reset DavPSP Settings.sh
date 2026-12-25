#!/bin/bash

sudo msgbox "This process will restore the default DavPSP settings.  Any settings you have changed will be reverted to the default settings."
my_var=`osk "Enter OK here to proceed." | tail -n 1`

if [[ $my_var = OK ]] || [[ $my_var = ok ]] ; then
  rm -f /rom/psp/davpsp/PSP/SYSTEM/davpsp.ini /rom2/psp/davpsp/PSP/SYSTEM/davpsp.ini
else
  sudo msgbox "You didn't type OK.  This script will exit now and no changes have been made from this process."
  printf "You didn't type OK.  This script will exit now and no changes have been made from this process." | tee -a "$LOG_FILE"
fi
