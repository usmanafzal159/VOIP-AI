#!/bin/bash

# Script to change SSH port and configure UFW firewall on Ubuntu 24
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

# Display current SSH configuration
print_status "Current SSH Configuration:"
current_ssh_port=$(ss -tlnp | grep sshd | awk '{print $4}' | cut -d':' -f2 | sort -u | head -1)
echo "Current SSH Port: ${current_ssh_port:-22}"
echo "SSH Service Status: $(systemctl is-active ssh)"
echo

# Display current UFW status
print_status "Current UFW Status:"
ufw status numbered | head -10
echo

# Collect user input for new SSH port
while true; do
    read -p "Enter new SSH port (1024-65535, not 22): " new_port
    
    # Check if port is a number
    if ! [[ "$new_port" =~ ^[0-9]+$ ]]; then
        print_error "Port must be a number"
        continue
    fi
    
    # Check port range
    if [ "$new_port" -lt 1024 ] || [ "$new_port" -gt 65535 ]; then
        print_error "Port must be between 1024 and 65535"
        continue
    fi
    
    # Check if port is not 22
    if [ "$new_port" -eq 22 ]; then
        print_error "New port cannot be 22"
        continue
    fi
    
    # Check if port is already in use
    if ss -tuln | grep -q ":$new_port "; then
        print_error "Port $new_port is already in use by another service"
        continue
    fi
    
    break
done

# Ask about additional UFW rules
echo
print_status "UFW Firewall Configuration:"
read -p "Allow SSH from specific IP/CIDR (optional, e.g., 192.168.1.0/24): " allowed_network
read -p "Allow additional ports (optional, comma-separated, e.g., 80,443): " additional_ports

# Ask about limiting SSH access
echo
read -p "Limit SSH access to specific IP/CIDR only? (y/N): " limit_ssh
if [[ $limit_ssh =~ ^[Yy]$ ]]; then
    while true; do
        read -p "Enter allowed IP/CIDR for SSH (e.g., 192.168.1.100/32): " ssh_allowed_ip
        if [[ $ssh_allowed_ip =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]{1,2})?$ ]]; then
            break
        else
            print_error "Invalid IP/CIDR format"
        fi
    done
fi

# Configuration summary
echo
print_status "Configuration Summary:"
echo "=========================="
echo "New SSH Port: $new_port"
echo "Current SSH Port: ${current_ssh_port:-22}"
echo "Allowed Network: ${allowed_network:-All networks}"
echo "Additional Ports: ${additional_ports:-None}"
if [[ $limit_ssh =~ ^[Yy]$ ]]; then
    echo "SSH Access Limited To: $ssh_allowed_ip"
else
    echo "SSH Access: All networks"
fi
echo "=========================="

# Final confirmation
read -p "Apply these changes? (y/N): " confirm
if [[ ! $confirm =~ ^[Yy]$ ]]; then
    print_warning "Configuration cancelled"
    exit 0
fi

# Backup current SSH configuration
print_status "Backing up current SSH configuration..."
backup_dir="/etc/ssh/backups"
mkdir -p "$backup_dir"
backup_file="$backup_dir/sshd_config.backup.$(date +%Y%m%d_%H%M%S)"
cp /etc/ssh/sshd_config "$backup_file"
print_status "Backup created: $backup_file"

# Backup UFW configuration
print_status "Backing up UFW configuration..."
ufw_backup_dir="/etc/ufw/backups"
mkdir -p "$ufw_backup_dir"
ufw_backup_file="$ufw_backup_dir/ufw.conf.backup.$(date +%Y%m%d_%H%M%S)"
cp /etc/ufw/ufw.conf "$ufw_backup_file"
cp /etc/ufw/user.rules "$ufw_backup_file.user.rules"
cp /etc/ufw/user6.rules "$ufw_backup_file.user6.rules"
print_status "UFW backup created: $ufw_backup_file"

# Step 1: Configure new SSH port
print_status "Configuring new SSH port ($new_port)..."

# Check if Port directive already exists in sshd_config
if grep -q "^Port " /etc/ssh/sshd_config; then
    # Replace existing Port directive
    sed -i "s/^Port .*/Port $new_port/" /etc/ssh/sshd_config
else
    # Add new Port directive after #Port 22
    sed -i "/^#Port 22/a Port $new_port" /etc/ssh/sshd_config
fi

# Also ensure the commented default port is visible
if ! grep -q "^#Port 22" /etc/ssh/sshd_config; then
    sed -i "s/^Port 22/#Port 22\nPort $new_port/" /etc/ssh/sshd_config
fi

# Add a comment for clarity
if ! grep -q "^# Custom SSH Port" /etc/ssh/sshd_config; then
    sed -i "1i # Custom SSH Port Configuration - Modified by script $(date +%Y-%m-%d)" /etc/ssh/sshd_config
fi

print_status "SSH configuration updated"

# Step 2: Configure UFW firewall
print_status "Configuring UFW firewall..."

# Ensure UFW is installed
if ! command -v ufw >/dev/null 2>&1; then
    print_status "Installing UFW..."
    apt update && apt install -y ufw
fi

# Reset UFW to defaults (optional - uncomment if you want clean setup)
# print_status "Resetting UFW to defaults..."
# ufw --force reset

# Enable UFW if not already enabled
if ! ufw status | grep -q "Status: active"; then
    print_status "Enabling UFW..."
    ufw --force enable
fi

# Configure UFW default policies
print_status "Setting UFW default policies..."
ufw default deny incoming
ufw default allow outgoing

# Allow current SSH port temporarily to avoid lockout
if [ -n "$current_ssh_port" ] && [ "$current_ssh_port" != "22" ]; then
    print_status "Allowing current SSH port ($current_ssh_port) temporarily..."
    ufw allow "$current_ssh_port/tcp"
fi

# Allow new SSH port
print_status "Allowing new SSH port ($new_port)..."
if [[ $limit_ssh =~ ^[Yy]$ ]]; then
    ufw allow from "$ssh_allowed_ip" to any port "$new_port" proto tcp
    print_status "SSH port $new_port allowed only from $ssh_allowed_ip"
else
    ufw allow "$new_port/tcp"
    print_status "SSH port $new_port allowed from all networks"
fi

# Allow additional networks if specified
if [ -n "$allowed_network" ]; then
    print_status "Allowing SSH from network: $allowed_network"
    ufw allow from "$allowed_network" to any port "$new_port" proto tcp
fi

# Allow additional ports if specified
if [ -n "$additional_ports" ]; then
    IFS=',' read -ra ports <<< "$additional_ports"
    for port in "${ports[@]}"; do
        port=$(echo "$port" | tr -d ' ')
        if [[ "$port" =~ ^[0-9]+$ ]]; then
            print_status "Allowing port: $port"
            ufw allow "$port/tcp"
        fi
    done
fi

# Step 3: Test SSH configuration before applying
print_status "Testing SSH configuration..."
if sshd -t; then
    print_status "SSH configuration test passed"
else
    print_error "SSH configuration test failed! Restoring backup..."
    cp "$backup_file" /etc/ssh/sshd_config
    exit 1
fi

# Step 4: Restart SSH service
print_status "Restarting SSH service..."
if systemctl restart ssh; then
    print_status "SSH service restarted successfully"
else
    print_error "Failed to restart SSH service"
    exit 1
fi

# Step 5: Reload UFW
print_status "Reloading UFW firewall..."
ufw reload

# Wait for services to stabilize
print_status "Waiting for services to stabilize..."
sleep 3

# Step 6: Verify configuration
print_status "Verifying new configuration..."

# Verify SSH is listening on new port
if ss -tlnp | grep -q ":$new_port "; then
    print_status "✓ SSH is listening on port $new_port"
else
    print_error "✗ SSH is not listening on port $new_port"
fi

# Verify UFW rules
print_status "Current UFW rules for SSH:"
ufw status | grep -E "($new_port|$current_ssh_port)" | while read -r rule; do
    echo "  $rule"
done

# Test SSH connectivity (if we're not limiting by IP or if we're on allowed IP)
print_status "Testing SSH connectivity..."
if [[ ! $limit_ssh =~ ^[Yy]$ ]] || ip addr show | grep -q "$ssh_allowed_ip"; then
    if timeout 5 bash -c "echo > /dev/tcp/localhost/$new_port"; then
        print_status "✓ SSH connectivity test passed"
    else
        print_warning "⚠ SSH connectivity test failed locally"
    fi
else
    print_warning "SSH access limited to $ssh_allowed_ip - local test skipped"
fi

# Display final configuration
echo
print_status "Final Configuration Summary:"
echo "=========================="
echo "SSH Service Status: $(systemctl is-active ssh)"
echo "SSH Listening Ports:"
ss -tlnp | grep sshd | awk '{print "  " $4}'
echo
echo "UFW Status:"
ufw status numbered | grep -E "($new_port|$current_ssh_port|${additional_ports//,/|})" | while read -r rule; do
    echo "  $rule"
done
echo "=========================="

# Security recommendations
echo
print_status "Security Recommendations:"
echo "1. Test SSH connection from another machine using port $new_port"
echo "2. Keep your SSH keys secure and use key-based authentication"
echo "3. Consider fail2ban for additional SSH protection"
echo "4. Regularly update your system and SSH package"

# Warning about old SSH port
if [ -n "$current_ssh_port" ] && [ "$current_ssh_port" != "$new_port" ]; then
    echo
    print_warning "Old SSH port ($current_ssh_port) is still allowed temporarily"
    read -p "Remove old SSH port ($current_ssh_port) from UFW? (y/N): " remove_old
    if [[ $remove_ssh =~ ^[Yy]$ ]]; then
        ufw delete allow "$current_ssh_port/tcp"
        print_status "Removed old SSH port ($current_ssh_port) from UFW"
    fi
fi

# Display backup information
echo
print_status "Backup files created:"
echo "SSH: $backup_file"
echo "UFW: $ufw_backup_file.*"

echo
print_status "SSH port change and firewall configuration complete!"
print_warning "Important: Always test SSH connection from another session before closing this one!"
print_warning "Use: ssh -p $new_port username@$(hostname -I | awk '{print $1}')"
