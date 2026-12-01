ShadowCypher Guard for Raspberry Pi
===================================

1. Plug the Pi into your router with a network cable and power it on.
   It takes a minute or two the first time.

2. On a phone or computer on the same network, open
       https://shadowcypher.local/
   (or the address shown on a screen plugged into the Pi). Your browser
   will warn about the certificate: the box made its own. Check that the
   fingerprint on the page matches the one on the Pi's screen, then go on.

3. Enter the setup code and choose a password. The code is on the Pi's
   screen, and in shadowcypher-setup.txt on this card after the first
   boot, if the Pi has no screen.

4. To block ads and trackers for every device: in your router's settings,
   under DHCP or LAN, set the DNS server to the Pi's address. Devices pick
   it up when they reconnect. The network watch works without this step.

   Also give the Pi a fixed address in the router (often called a DHCP
   reservation), so the DNS setting keeps pointing at it.

What it does: blocks ads, trackers and malware hosts for every device using
it as DNS, sends all other lookups encrypted (DNS over HTTPS), warns when a
device pretends to be the router (ARP spoofing) and pushes back, warns about
rogue DHCP servers and rogue IPv6 routers, and lists the devices it sees.
