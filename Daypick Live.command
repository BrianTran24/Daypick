#!/bin/zsh
cd "${0:A:h}" || exit 1
xcrun swift macos/Live/Launcher.swift || { echo "The preview failed to start. See the messages above."; read -r "?Press Return to close"; }
