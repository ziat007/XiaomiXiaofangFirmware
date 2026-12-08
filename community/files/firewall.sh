#!/bin/sh
# Minimal inbound filtering for the camera.
#
# The GrumpyMeow image ships telnetd (root/ismart12), boa (basic auth on every
# URL) and the RTSP/talkback ports listening on all addresses. Anyone on the
# IoT VLAN could reach them. This restricts those four ports to the networks
# that actually use them and drops them from everything else.
#
# Deliberately narrow: the INPUT policy stays ACCEPT and only these ports are
# filtered, so a mistake here cannot make the camera unreachable in some other
# way. Rules are rebuilt from scratch each run, so it is safe to call on every
# boot.
#
#   port 23   telnet      admin only
#   port 8000 boa         WebAdmin (admin LAN) + Home Assistant (motion JSON)
#   port 554  RTSP        go2rtc relay + HA camera + admin
#   port 8004 talkback    Home Assistant + admin

ALLOW_NETS="192.168.0.0/24 192.168.60.0/24 192.168.61.0/24"
PORTS="23 8000 554 8004"

# Rebuild only the rules we own: flush everything, then re-add. The image boots
# with an empty table, so "flush" is equivalent to "reset to stock".
iptables -F INPUT 2>/dev/null

for net in $ALLOW_NETS; do
  for port in $PORTS; do
    iptables -A INPUT -p tcp -s "$net" --dport "$port" -j ACCEPT 2>/dev/null
  done
done

for port in $PORTS; do
  iptables -A INPUT -p tcp --dport "$port" -j DROP 2>/dev/null
done

logger -t firewall "inbound restricted: $PORTS from $ALLOW_NETS, dropped otherwise"
