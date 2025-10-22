#!/bin/bash
echo "=== COMPLETE VoIP DIAGNOSTIC ==="
echo ""

echo "1. ASTERISK SERVICE STATUS:"
systemctl status asterisk --no-pager -l
echo ""

echo "2. NETWORK PORTS (UDP):"
echo "--- UDP Ports ---"
ss -ulpn | grep -E "5060|asterisk"
netstat -ulpn | grep -E "5060|asterisk" 2>/dev/null
echo ""

echo "3. PROCESS CHECK:"
ps aux | grep asterisk
echo ""

echo "4. PJSIP STATUS:"
timeout 3 asterisk -rx "pjsip show transports" 2>/dev/null || echo "Asterisk CLI not responding"
echo ""

echo "5. FIREWALL STATUS:"
ufw status
echo ""

echo "6. MODULES LOADED:"
timeout 3 asterisk -rx "module show like pjsip" 2>/dev/null || echo "Cannot check modules"
echo ""

echo "7. RECENT SYSTEM LOGS:"
journalctl -u asterisk --no-pager -l --since "1 minute ago" | tail -10
echo ""

echo "8. NETWORK CONNECTIVITY:"
ping -c 2 10.10.110.1 2>/dev/null && echo "Ping to Yeastar (10.10.110.1): SUCCESS" || echo "Ping to Yeastar: FAILED"
echo ""

echo "=== DIAGNOSTIC COMPLETE ==="
