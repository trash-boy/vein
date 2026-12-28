# VHS tape for recording a crisp 20-second terminal demo GIF of `vein`.
# Install VHS (https://github.com/charmbracelet/vhs), build `./vein`, then run:
#   vhs scripts/demo.tape

Output docs/vein-cli-demo.gif
Set Shell "bash"
Set FontSize 14
Set Width 1000
Set Height 560
Set Theme "TokyoNight"
Set Padding 16

Type "./vein run --bg --name agent -- /bin/sh -c 'echo \"Planning patch...\"; sleep 0.5; printf \"Do you want to proceed? [y/N] \"; read a; echo \"Applied ($a)!\"; sleep 2'"
Enter
Sleep 1.2s

Type "./vein wait agent --until blocked --timeout 5"
Enter
Sleep 1.5s

Type "./vein ls"
Enter
Sleep 1.5s

Type "./vein keys agent y enter"
Enter
Sleep 1s

Type "./vein read agent --lines 10"
Enter
Sleep 1.5s

Type "./vein kill --all && ./vein daemon stop"
Enter
Sleep 1s
