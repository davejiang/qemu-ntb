#!/bin/sh
# Demo setup (runs at boot in both VMs, then a shell opens).
# IP network over NTB: a = 10.99.0.1, b = 10.99.0.2.
ME="$1"
case "$ME" in a) IP=10.99.0.1; PIP=10.99.0.2 ;; *) IP=10.99.0.2; PIP=10.99.0.1 ;; esac
export PATH=/usr/local/bin:$PATH
SHARE=/mnt/share

ls /sys/class/net > /tmp/net.before
modprobe ntb
insmod $SHARE/ntb_hw_qntb.ko
modprobe ntb_transport use_dma=1
modprobe ntb_netdev
sleep 1
IF=$(ls /sys/class/net | grep -vxF -f /tmp/net.before | head -n 1)
ip addr add $IP/24 dev $IF
ip link set $IF up
cp $SHARE/tcpblast /usr/bin/ 2>/dev/null

if [ "$ME" = b ]; then
    mkdir -p /tmp/www
    cat > /tmp/www/index.html <<HTML
<h1>Hello, this is $(hostname)</h1>
<p>This page came over a virtual PCIe NTB (qntb) between two virtual machines.</p>
HTML
    httpd -h /tmp/www -p 80
    tcpblast -l 5000 > /tmp/tcpblast.log 2>&1 &
fi

printf '\n\033[1m== qntb demo: %s (%s), NTB interface %s\033[0m\n' "$(hostname)" "$IP" "$IF"
echo "   Waiting for the link..."
i=0
until [ "$(cat /sys/class/net/$IF/carrier 2>/dev/null)" = 1 ] || [ $i -gt 300 ]; do
    i=$((i + 1)); sleep 0.1
done
[ "$(cat /sys/class/net/$IF/carrier)" = 1 ] && echo "   NTB link is up." || echo "   (link not up yet, wait for the other VM)"
cat <<HELP
   Things to try:
     ping $PIP
     wget -qO- http://10.99.0.2/            (b's web page)    
     tcpblast 10.99.0.2 5000 64             (64 MiB from a, integrity + speed; on b: cat /tmp/tcpblast.log)
     nc -l -p 7000   /   nc $PIP 7000       (chat between the two VMs)
     cat /sys/kernel/debug/ntb_transport/*/qp0/stats
     poweroff -f                            (power off the VM)
HELP
