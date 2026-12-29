#!/bin/bash
sha256sum /etc/os-release /usr/lib/os-release /etc/issue /etc/issue.net /etc/lsb-release /etc/ssh/sshd_config /etc/netplan/* /etc/default/grub /boot/grub/grub.cfg 2>/dev/null
ls /etc/update-motd.d | sha256sum
ls /root/.ssh /boot
