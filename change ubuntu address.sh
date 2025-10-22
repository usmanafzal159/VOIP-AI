#!/bin/bash

# Script to change network configuration from DHCP to static IP on Ubuntu 24
# Run with sudo privileges

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_status() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_debug() {
    echo -e "${BLUE}[DEBUG]${NC} $1"
}

# Check if running as root
if [ "$EUID" -ne 0 ]; then
    print_error "Please run this script as root or using sudo"
    exit 1
fi

# Check if this is Ubuntu
if ! grep -q "Ubuntu" /etc/os-release; then
    print_warning "This script is optimized for Ubuntu. Continue anyway? (y/N)"
    read -r confirm
    if [[ ! $confirm =~ ^[Yy]$ ]]; then
        exit 0
    fi
fi

# Detect available network interfaces
print_status "Detecting network interfaces..."
interfaces=$(ip link show | grep -E "^[0-9]+:" | grep -v "lo:" | awk -F: '{print $2}' | tr -d ' ' | sed 's/@.*$//')

if [ -z "$interfaces" ]; then
    print_error "No network interfaces found!"
    exit 1
fi

print_status "Available network interfaces:"
echo "$interfaces"

# Select network interface
echo
print_warning "Select the network interface you want to configure:"
select interface in $interfaces; do
    if [ -n "$interface" ]; then
        break
    else
        print_error "Invalid selection"
    fi
done

print_status "Selected interface: $interface"

# Get current configuration
print_status "Current network configuration for $interface:"
current_ip=$(ip addr show "$interface" | grep "inet " | awk '{print $2}')
current_gateway=$(ip route | grep "default" | grep "$interface" | awk '{print $3}' | head -1)

if [ -n "$current_ip" ]; then
    echo "Current IP: $current_ip"
else
    echo "Current IP: Not configured or using DHCP"
fi

if [ -n "$current_gateway" ]; then
    echo "Current Gateway: $current_gateway"
else
    echo "Current Gateway: Not configured"
fi

# Check if NetworkManager is managing the interface
if command -v nmcli >/dev/null 2>&1; then
    if nmcli dev show "$interface" >/dev/null 2>&1; then
        print_warning "NetworkManager is managing $interface. The script will configure NetPlan instead."
    fi
fi

echo

# Collect user input
print_status "Please enter the static network configuration:"

# Static IP Address
while true; do
    read -p "Static IP Address with CIDR (e.g., 192.168.1.100/24): " static_ip
    if [[ $static_ip =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]{1,2}$ ]]; then
        # Validate the IP part
        ip_part=$(echo "$static_ip" | cut -d'/' -f1)
        if [[ $ip_part =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            break
        else
            print_error "Invalid IP address format"
        fi
    else
        print_error "Please use CIDR notation (e.g., 192.168.1.100/24)"
    fi
done

# Extract IP and CIDR for gateway validation
ip_address=$(echo "$static_ip" | cut -d'/' -f1)
cidr=$(echo "$static_ip" | cut -d'/' -f2)

# Gateway
while true; do
    read -p "Gateway (e.g., 192.168.1.1): " gateway
    if [[ $gateway =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        # Basic gateway validation - should be in the same network
        if [[ $gateway == "$ip_address" ]]; then
            print_error "Gateway cannot be the same as the IP address"
        else
            break
        fi
    else
        print_error "Invalid gateway format"
    fi
done

# DNS Servers
while true; do
    read -p "DNS Servers (space-separated, e.g., 8.8.8.8 1.1.1.1): " dns_servers
    if [ -z "$dns_servers" ]; then
        dns_servers="8.8.8.8 1.1.1.1"
        print_status "Using default DNS servers: $dns_servers"
        break
    else
        # Validate DNS servers
        valid_dns=true
        for dns in $dns_servers; do
            if [[ ! $dns =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                print_error "Invalid DNS server format: $dns"
                valid_dns=false
                break
            fi
        done
        if [ "$valid_dns" = true ]; then
            break
        fi
    fi
done

# Domain
read -p "Domain name (optional, e.g., local.lan): " domain_name

# Search domains
read -p "Search domains (optional, space-separated): " search_domains

# Hostname
current_hostname=$(hostname)
read -p "Hostname (leave empty to keep current: $current_hostname): " new_hostname
new_hostname=${new_hostname:-$current_hostname}

# MTU (optional)
read -p "MTU (optional, leave empty for default): " mtu_value

# Display configuration summary
echo
print_status "Configuration Summary:"
echo "=========================="
echo "Interface: $interface"
echo "Static IP: $static_ip"
echo "Gateway: $gateway"
echo "DNS Servers: $dns_servers"
echo "Domain: $domain_name"
echo "Search Domains: $search_domains"
echo "Hostname: $new_hostname"
echo "MTU: ${mtu_value:-default}"
echo "=========================="

# Confirmation
read -p "Apply this configuration? (y/N): " confirm
if [[ ! $confirm =~ ^[Yy]$ ]]; then
    print_warning "Configuration cancelled"
    exit 0
fi

# Backup current NetPlan configuration
print_status "Backing up current NetPlan configuration..."
backup_dir="/etc/netplan/backups"
mkdir -p "$backup_dir"
backup_file="$backup_dir/$(date +%Y%m%d_%H%M%S)_netplan_backup.yaml"

# Find all netplan yaml files and backup them
for netplan_file in /etc/netplan/*.yaml; do
    if [ -f "$netplan_file" ]; then
        cp "$netplan_file" "${backup_file%.yaml}_$(basename $netplan_file)"
        print_status "Backed up: $netplan_file"
    fi
done

# Create new NetPlan configuration
print_status "Creating new NetPlan configuration..."

# Determine the next available netplan file number
netplan_number="01"
for file in /etc/netplan/*.yaml; do
    if [ -f "$file" ]; then
        base=$(basename "$file")
        if [[ $base =~ ^([0-9]+)-.*\.yaml$ ]]; then
            num=${BASH_REMATCH[1]}
            if [ "$num" -ge "$netplan_number" ]; then
                netplan_number=$(printf "%02d" $((num + 1)))
            fi
        fi
    fi
done

netplan_file="/etc/netplan/${netplan_number}-static-${interface}.yaml"

# Build the NetPlan configuration
cat > "$netplan_file" << EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    $interface:
      dhcp4: no
      dhcp6: no
      addresses:
        - $static_ip
      routes:
        - to: default
          via: $gateway
      nameservers:
        addresses: [$(echo $dns_servers | tr ' ' ',')]
EOF

# Add optional parameters
if [ -n "$domain_name" ]; then
    sed -i "/nameservers:/a \        search: [$domain_name]" "$netplan_file"
fi

if [ -n "$search_domains" ]; then
    # If domain_name already exists, append to it, otherwise create new search line
    if grep -q "search:" "$netplan_file"; then
        current_search=$(grep "search:" "$netplan_file" | sed 's/.*search: \[\([^]]*\)\].*/\1/')
        sed -i "s/search: \[$current_search\]/search: [$current_search, $search_domains]/" "$netplan_file"
    else
        sed -i "/nameservers:/a \        search: [$search_domains]" "$netplan_file"
    fi
fi

if [ -n "$mtu_value" ]; then
    sed -i "/dhcp6: no/a \      mtu: $mtu_value" "$netplan_file"
fi

print_status "NetPlan configuration file created: $netplan_file"

# Display the generated configuration
echo
print_status "Generated NetPlan configuration:"
cat "$netplan_file"
echo

# Validate NetPlan configuration
print_status "Validating NetPlan configuration..."
if netplan generate; then
    print_status "NetPlan configuration validation successful"
else
    print_error "NetPlan configuration validation failed!"
    print_error "Please check the configuration and try again"
    exit 1
fi

# Apply NetPlan configuration
print_status "Applying NetPlan configuration..."
if netplan apply; then
    print_status "NetPlan configuration applied successfully"
else
    print_error "Failed to apply NetPlan configuration!"
    print_warning "Trying with timeout..."
    netplan apply --timeout 30
fi

# Configure hostname if changed
if [ "$new_hostname" != "$current_hostname" ]; then
    print_status "Setting hostname to: $new_hostname"
    hostnamectl set-hostname "$new_hostname"
    
    # Update /etc/hosts
    if grep -q "127.0.1.1" /etc/hosts; then
        sed -i "s/^127.0.1.1.*$/127.0.1.1\t$new_hostname/g" /etc/hosts
    else
        echo -e "127.0.1.1\t$new_hostname" >> /etc/hosts
    fi
fi

# Wait for network to stabilize
print_status "Waiting for network to stabilize..."
sleep 5

# Test configuration
echo
print_status "Testing new configuration..."

# Verify IP configuration
new_ip=$(ip addr show "$interface" | grep "inet " | awk '{print $2}')
if [ -n "$new_ip" ]; then
    print_status "IP configuration applied successfully: $new_ip"
else
    print_error "Failed to apply IP configuration"
fi

# Test gateway connectivity
print_status "Testing gateway connectivity..."
if ping -c 3 -W 2 -I "$interface" "$gateway" &> /dev/null; then
    print_status "✓ Gateway is reachable"
else
    print_warning "⚠ Gateway is not reachable via $interface"
fi

# Test DNS resolution
print_status "Testing DNS resolution..."
if nslookup google.com &> /dev/null; then
    print_status "✓ DNS resolution is working"
else
    print_warning "⚠ DNS resolution may not be working"
fi

# Test internet connectivity
print_status "Testing internet connectivity..."
if ping -c 2 -W 3 8.8.8.8 &> /dev/null; then
    print_status "✓ Internet connectivity is working"
else
    print_warning "⚠ No internet connectivity"
fi

# Display final network configuration
echo
print_status "Final network configuration for $interface:"
ip addr show "$interface" | grep "inet " | while read -r line; do
    echo "  $line"
done

echo
print_status "Routing table:"
ip route show | grep -E "default|$interface" | while read -r line; do
    echo "  $line"
done

echo
print_status "DNS configuration:"
systemd-resolve --status 2>/dev/null | grep -A5 "DNS Servers" | head -6 || cat /etc/resolv.conf

# Display backup information
echo
print_status "Backup created: $backup_file"
print_warning "You can revert to the previous configuration by:"
print_warning "1. sudo cp $backup_file /etc/netplan/"
print_warning "2. sudo netplan apply"

echo
print_status "Static IP configuration complete!"
print_status "Interface: $interface"
print_status "Static IP: $static_ip"
print_status "Hostname: $(hostname)"

if [ -n "$domain_name" ]; then
    print_status "Domain: $domain_name"
fi

echo
print_warning "If you experience network issues, restart the system or run:"
print_warning "sudo netplan apply"
