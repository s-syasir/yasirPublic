#!/bin/bash
# Script that updates the aptlist.txt, installedpackages.txt and the .tar.gz backup of apt packages at the /home/yasir folder


# Backing up apt lists in server
# Outdated ones that were pain in the ass
#sudo apt list --installed > ~/aptlist.txt &
#sudo apt-clone clone /home/yasir/apt-clone-state.tar.gz &
# Resolve the home to write into from the invoking user, not $HOME: a `sudo <script>`
# call site makes $HOME /root, which is how this silently wrote to the wrong place.
target="${SUDO_USER:-$(id -un)}"
dest="$(getent passwd "$target" | cut -d: -f6)/installedpackages.txt"
apt-mark showmanual > "$dest"
chown "$target" "$dest" 2>/dev/null || true
