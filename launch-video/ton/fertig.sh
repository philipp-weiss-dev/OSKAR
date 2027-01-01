#!/bin/zsh
# Bild und Ton zusammenführen, Metadaten entfernen -> out/oskar-launch.mp4
cd ${0:a:h}/..; FF=${FFMPEG:-$HOME/OSKARFilm/ff}
$FF -v error -y -i out/roh.mp4 -i public/ton.wav -map 0:v -map 1:a -c:v copy -c:a aac -b:a 320k -t 60 -map_metadata -1 -map_chapters -1 -fflags +bitexact -flags:v +bitexact -flags:a +bitexact -movflags +faststart out/oskar-launch.mp4
