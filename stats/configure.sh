#!/bin/sh
set -eu

style=${1:-numbers}
case "$style" in
	original|graphs|numbers) ;;
	*) echo "Usage: $0 [original|graphs|numbers]" >&2; exit 2 ;;
esac

if [ "$#" -gt 0 ] && pgrep -x Stats >/dev/null; then
	osascript -e 'tell application id "eu.exelban.Stats" to quit'
fi

pref() {
	defaults write eu.exelban.Stats "$@"
}

pref setupProcess -bool true
pref CombinedModules -bool true
pref CombinedModules_display -string widgets
pref CombinedModules_spacing -string 4

position=0
for module in CPU RAM GPU Network; do
	pref "${module}_state" -bool true
	pref "${module}_position" -int "$position"
	position=$((position + 1))
done
pref Battery_state -bool false
pref Disk_state -bool false

pref Network_widget -string speed
pref Network_speed_mode -string twoRows

case "$style" in
	original|graphs)
		show_value=false
		[ "$style" != original ] || show_value=true
		for module in CPU RAM GPU; do
			pref "${module}_widget" -string line_chart
			pref "${module}_line_chart_value" -bool "$show_value"
			pref "${module}_line_chart_box" -bool false
		done
		pref CPU_line_chart_color -string 'custom:#8CBEFFFF'
		pref RAM_line_chart_color -string 'custom:#B4DC96FF'
		pref GPU_line_chart_color -string 'custom:#D4A2FFFF'
		;;
	numbers)
		for module in CPU RAM GPU; do
			pref "${module}_widget" -string mini
			pref "${module}_mini_label" -bool true
			pref "${module}_mini_alignment" -string center
		done
		pref CPU_mini_color -string 'custom:#8CBEFFFF'
		pref RAM_mini_color -string 'custom:#B4DC96FF'
		pref GPU_mini_color -string 'custom:#D4A2FFFF'
		;;
esac

if [ "$style" = original ]; then
	pref Network_speed_icon -string dots
	pref Network_speed_iconColor -string default
	pref Network_speed_uploadColor -string secondRed
	pref Network_speed_downloadColor -string secondBlue
else
	pref Network_speed_icon -string arrows
	if [ "$style" = numbers ]; then
		pref Network_speed_iconColor -string constant
		pref Network_speed_uploadColor -string secondRed
		pref Network_speed_downloadColor -string secondBlue
	else
		pref Network_speed_iconColor -string none
	fi
fi

if [ "$#" -gt 0 ]; then
	open -g -a Stats
fi
