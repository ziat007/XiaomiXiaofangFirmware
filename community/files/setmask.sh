#!/bin/sh
#
# setmask.sh - privacy mask helper for the Xiaomi Xiaofang (SN98660 / snx_isp)
#
# The ISP privacy mask is a 16x12 grid of cells (120x90 px each at 1080p).
# Six 32-bit words hold 192 bits, row-major, LSB first:
#     word = row / 2
#     bit  = (row % 2) * 16 + col
#
# The mask is LATCHED when enable is written, so the order always is:
#     enable=0 -> write mask -> enable=1
# Writing the mask while enabled does nothing to the live picture.
#
# Usage:
#   setmask.sh status
#   setmask.sh off                 disable and clear
#   setmask.sh all                 mask the whole frame
#   setmask.sh rect X Y W H        mask a rectangle in pixels (1920x1080 frame)
#   setmask.sh on                  re-apply the mask saved in $CONF
#
# Examples:
#   setmask.sh rect 0 0 480 270       # top-left quarter
#   setmask.sh rect 1500 800 420 280  # bottom-right corner
#   setmask.sh off

PM=/proc/isp/pm
CONF=/etc/privacy_mask.conf
CELL_W=120
CELL_H=90
MAX_COL=15
MAX_ROW=11

apply() {
	# $1..$6 = the six words
	echo 0x0 > $PM/enable
	echo "$1 $2 $3 $4 $5 $6" > $PM/mask
	echo 0x1 > $PM/enable
	echo "$1 $2 $3 $4 $5 $6" > $CONF
}

case "$1" in
status)
	echo "enable = $(cat $PM/enable)"
	echo "mask   = $(cat $PM/mask)"
	[ -f $CONF ] && echo "saved  = $(cat $CONF)"
	;;
off)
	echo 0x0 > $PM/enable
	echo "0x0 0x0 0x0 0x0 0x0 0x0" > $PM/mask
	rm -f $CONF
	echo "privacy mask disabled"
	;;
all)
	apply 0xffffffff 0xffffffff 0xffffffff 0xffffffff 0xffffffff 0xffffffff
	echo "whole frame masked"
	;;
on)
	if [ ! -f $CONF ]; then
		echo "no saved mask ($CONF missing); use 'rect' or 'all' first" >&2
		exit 1
	fi
	set -- $(cat $CONF)
	apply "$1" "$2" "$3" "$4" "$5" "$6"
	echo "saved mask re-applied"
	;;
rect)
	if [ $# -ne 5 ]; then
		echo "usage: $0 rect X Y W H" >&2
		exit 1
	fi
	x=$2; y=$3; w=$4; h=$5
	c0=$((x / CELL_W))
	r0=$((y / CELL_H))
	c1=$(((x + w - 1) / CELL_W))
	r1=$(((y + h - 1) / CELL_H))
	[ $c0 -lt 0 ] && c0=0
	[ $r0 -lt 0 ] && r0=0
	[ $c1 -gt $MAX_COL ] && c1=$MAX_COL
	[ $r1 -gt $MAX_ROW ] && r1=$MAX_ROW

	# six words, built two rows at a time
	set -- 0 0 0 0 0 0
	r=$r0
	while [ $r -le $r1 ]; do
		# 16-bit row value
		rowval=0
		c=$c0
		while [ $c -le $c1 ]; do
			rowval=$((rowval | (1 << c)))
			c=$((c + 1))
		done
		# which word, and which half
		wi=$((r / 2))
		if [ $((r % 2)) -eq 0 ]; then
			wv=$rowval
		else
			wv=$((rowval << 16))
		fi
		# accumulate into positional parameter wi+1
		i=1
		out=""
		for v in "$@"; do
			if [ $i -eq $((wi + 1)) ]; then
				out="$out $(printf '0x%08x' $((v | wv)))"
			else
				out="$out $(printf '0x%08x' $v)"
			fi
			i=$((i + 1))
		done
		set -- $out
		r=$((r + 1))
	done

	apply "$1" "$2" "$3" "$4" "$5" "$6"
	echo "masked cells col $c0-$c1 row $r0-$r1"
	;;
*)
	echo "usage: $0 status|off|all|on|rect X Y W H" >&2
	exit 1
	;;
esac
