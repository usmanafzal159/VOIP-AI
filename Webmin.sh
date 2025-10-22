#!/bin/bash

# Script to install Webmin on Ubuntu 24, change port, and configure SSL
# Certificate paths: /etc/cert/key.pem and /etc/cert/fullchain.pem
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

# Display current system information
print_status "System Information:"
echo "Ubuntu Version: $(lsb_release -d | cut -f2)"
echo "Hostname: $(hostname)"
echo "IP Address: $(hostname -I | awk '{print $1}')"
echo

# Check if Webmin is already installed
if dpkg -l | grep -q webmin; then
    print_warning "Webmin is already installed!"
    current_webmin_port=$(grep "^port=" /etc/webmin/miniserv.conf 2>/dev/null | cut -d= -f2)
    echo "Current Webmin port: ${current_webmin_port:-10000}"
    read -p "Do you want to reconfigure Webmin? (y/N): " reconfigure
    if [[ ! $reconfigure =~ ^[Yy]$ ]]; then
        exit 0
    fi
    print_status "Stopping Webmin service..."
    systemctl stop webmin
fi

# Collect user input
print_status "Webmin Installation Configuration"

# Get new port number
while true; do
    read -p "Enter new Webmin port (1024-65535, not 10000): " new_port
    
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
    
    # Check if port is not 10000
    if [ "$new_port" -eq 10000 ]; then
        print_error "New port cannot be 10000"
        continue
    fi
    
    # Check if port is already in use
    if ss -tuln | grep -q ":$new_port "; then
        print_error "Port $new_port is already in use by another service"
        continue
    fi
    
    break
done

# SSL Certificate configuration
echo
print_status "SSL Certificate Configuration"
print_status "Using certificate paths:"
echo "Private Key: /etc/cert/key.pem"
echo "Certificate: /etc/cert/fullchain.pem"

# Check if certificates exist
ssl_key="/etc/cert/key.pem"
ssl_cert="/etc/cert/fullchain.pem"

if [ -f "$ssl_key" ] && [ -f "$ssl_cert" ]; then
    print_status "✓ SSL certificate files found"
    print_status "Certificate details:"
    openssl x509 -in "$ssl_cert" -noout -subject -dates 2>/dev/null || print_warning "Could not read certificate details"
else
    print_warning "SSL certificate files not found in /etc/cert/"
    echo "Please ensure you have:"
    echo "  - /etc/cert/key.pem (private key)"
    echo "  - /etc/cert/fullchain.pem (certificate chain)"
    read -p "Continue anyway? Webmin will use self-signed certificates if these are missing. (y/N): " continue_missing
    if [[ ! $continue_missing =~ ^[Yy]$ ]]; then
        exit 0
    fi
fi

# UFW firewall configuration
echo
read -p "Configure UFW firewall to allow port $new_port? (Y/n): " configure_ufw

# Additional security
read -p "Restrict Webmin access to specific IP/CIDR? (y/N): " restrict_access
if [[ $restrict_access =~ ^[Yy]$ ]]; then
    while true; do
        read -p "Enter allowed IP/CIDR (e.g., 192.168.1.0/24): " allowed_network
        if [[ $allowed_network =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]{1,2})?$ ]]; then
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
echo "Webmin Port: $new_port"
echo "SSL Private Key: $ssl_key"
echo "SSL Certificate: $ssl_cert"
echo "Configure UFW: ${configure_ufw:-Yes}"
if [[ $restrict_access =~ ^[Yy]$ ]]; then
    echo "Restricted Access: $allowed_network"
else
    echo "Restricted Access: All networks"
fi
echo "=========================="

# Final confirmation
read -p "Apply these changes? (y/N): " confirm
if [[ ! $confirm =~ ^[Yy]$ ]]; then
    print_warning "Installation cancelled"
    exit 0
fi

# Step 1: Update system and install dependencies
print_status "Updating system packages..."
apt update
apt upgrade -y

print_status "Installing dependencies..."
apt install -y wget curl gnupg2 software-properties-common openssl

# Step 2: Add Webmin repository and install
if ! dpkg -l | grep -q webmin; then
    print_status "Adding Webmin repository..."
    echo "deb https://download.webmin.com/download/repository sarge contrib" > /etc/apt/sources.list.d/webmin.list

    print_status "Adding Webmin GPG key..."
    wget -q -O - https://download.webmin.com/jcameron-key.asc | gpg --dearmor > /etc/apt/trusted.gpg.d/webmin.gpg

    print_status "Updating package list..."
    apt update

    print_status "Installing Webmin..."
    apt install -y webmin

    if [ $? -ne 0 ]; then
        print_error "Failed to install Webmin via repository. Trying alternative method..."
        
        # Alternative installation method
        wget https://download.webmin.com/devel/tarballs/webmin-current.tar.gz
        tar -xf webmin-current.tar.gz
        cd webmin-* || exit 1
        ./setup.sh /usr/local/webmin
        cd ..
        rm -rf webmin-* webmin-current.tar.gz
    fi
else
    print_status "Webmin is already installed, skipping installation..."
fi

# Step 3: Stop Webmin service before configuration
print_status "Stopping Webmin service..."
systemctl stop webmin

# Step 4: Backup original configuration
print_status "Backing up original Webmin configuration..."
backup_dir="/etc/webmin/backups"
mkdir -p "$backup_dir"
backup_file="$backup_dir/miniserv.conf.backup.$(date +%Y%m%d_%H%M%S)"
cp /etc/webmin/miniserv.conf "$backup_file"
print_status "Backup created: $backup_file"

# Step 5: Configure Webmin port
print_status "Configuring Webmin port to $new_port..."

# Update port in miniserv.conf
if grep -q "^port=" /etc/webmin/miniserv.conf; then
    sed -i "s/^port=.*/port=$new_port/" /etc/webmin/miniserv.conf
else
    echo "port=$new_port" >> /etc/webmin/miniserv.conf
fi

# Also update listen address
if grep -q "^listen=" /etc/webmin/miniserv.conf; then
    sed -i "s/^listen=.*/listen=$new_port/" /etc/webmin/miniserv.conf
else
    echo "listen=$new_port" >> /etc/webmin/miniserv.conf
fi

# Step 6: Configure SSL certificates
print_status "Configuring SSL certificates..."

# Create /etc/cert directory if it doesn't exist
mkdir -p /etc/cert

# Update SSL configuration in miniserv.conf
sed -i "s|^keyfile=.*|keyfile=$ssl_key|" /etc/webmin/miniserv.conf
sed -i "s|^certfile=.*|certfile=$ssl_cert|" /etc/webmin/miniserv.conf

# Force SSL and disable weak protocols
sed -i "s/^ssl=.*/ssl=1/" /etc/webmin/miniserv.conf
sed -i "s/^no_ssl2=.*/no_ssl2=1/" /etc/webmin/miniserv.conf
sed -i "s/^no_ssl3=.*/no_ssl3=1/" /etc/webmin/miniserv.conf

# Step 7: Configure access restrictions if requested
if [[ $restrict_access =~ ^[Yy]$ ]]; then
    print_status "Configuring access restrictions for $allowed_network..."
    
    # Allow the specified network
    if grep -q "^allow=" /etc/webmin/miniserv.conf; then
        sed -i "s|^allow=.*|allow=$allowed_network|" /etc/webmin/miniserv.conf
    else
        echo "allow=$allowed_network" >> /etc/webmin/miniserv.conf
    fi
fi

# Step 8: Set proper permissions for SSL files
print_status "Setting permissions for SSL files..."

if [ -f "$ssl_key" ]; then
    chmod 600 "$ssl_key"
    chown root:root "$ssl_key"
    print_status "✓ Set permissions for private key"
else
    print_warning "Private key not found: $ssl_key"
fi

if [ -f "$ssl_cert" ]; then
    chmod 644 "$ssl_cert"
    chown root:root "$ssl_cert"
    print_status "✓ Set permissions for certificate"
else
    print_warning "Certificate not found: $ssl_cert"
fi

# Step 9: Generate self-signed certificates if needed
if [ ! -f "$ssl_key" ] || [ ! -f "$ssl_cert" ]; then
    print_status "Generating self-signed certificates..."
    openssl req -new -newkey rsa:2048 -days 365 -nodes -x509 \
        -keyout "$ssl_key" \
        -out "$ssl_cert" \
        -subj "/C=US/ST=State/L=City/O=Organization/CN=$(hostname -f)"
    chmod 600 "$ssl_key"
    chmod 644 "$ssl_cert"
    print_status "✓ Generated self-signed certificates"
fi

# Step 10: Update Webmin configuration
print_status "Updating Webmin configuration..."
/usr/share/webmin/run-postinstalls

# Step 11: Configure UFW firewall
if [[ ! $configure_ufw =~ ^[Nn]$ ]]; then
    print_status "Configuring UFW firewall..."
    
    if ! command -v ufw >/dev/null 2>&1; then
        print_status "Installing UFW..."
        apt install -y ufw
    fi
    
    # Enable UFW if not active
    if ! ufw status | grep -q "Status: active"; then
        ufw --force enable
    fi
    
    # Allow Webmin port
    if [[ $restrict_access =~ ^[Yy]$ ]]; then
        ufw allow from "$allowed_network" to any port "$new_port" proto tcp
        print_status "UFW: Allowed $allowed_network to port $new_port"
    else
        ufw allow "$new_port/tcp"
        print_status "UFW: Allowed port $new_port from all networks"
    fi
fi

# Step 12: Start Webmin service
print_status "Starting Webmin service..."
systemctl start webmin
systemctl enable webmin

# Wait for service to start
sleep 5

# Step 13: Verify installation
print_status "Verifying Webmin installation..."

# Check if Webmin is running
if systemctl is-active --quiet webmin; then
    print_status "✓ Webmin service is running"
else
    print_error "✗ Webmin service failed to start"
    systemctl status webmin
    exit 1
fi

# Check if Webmin is listening on the new port
if ss -tlnp | grep -q ":$new_port "; then
    print_status "✓ Webmin is listening on port $new_port"
else
    print_error "✗ Webmin is not listening on port $new_port"
    exit 1
fi

# Test SSL configuration
print_status "Testing SSL configuration..."
if timeout 10 bash -c "echo | openssl s_client -connect localhost:$new_port -servername $(hostname) 2>/dev/null | grep -q 'Verify return code'"; then
    print_status "✓ SSL configuration is working"
else
    print_warning "⚠ SSL configuration test inconclusive - check manually"
fi

# Step 14: Display final configuration
echo
print_status "🎉 Webmin Installation Complete!"
echo "=========================================="
echo "📱 Access Webmin via:"
echo "   https://$(hostname -I | awk '{print $1}'):$new_port"
echo "   https://$(hostname -f):$new_port"
echo ""
echo "🔧 Configuration:"
echo "   Port: $new_port"
echo "   SSL Key: $ssl_key"
echo "   SSL Cert: $ssl_cert"
echo "   Service: $(systemctl is-active webmin)"
echo ""
echo "📁 Important Files:"
echo "   Webmin Config: /etc/webmin/miniserv.conf"
echo "   Webmin Logs: /var/webmin/miniserv.log"
echo "   Backup: $backup_file"
echo "=========================================="

# Display troubleshooting information
echo
print_status "Troubleshooting Commands:"
echo "🔍 Check status:   systemctl status webmin"
echo "📋 Check logs:     tail -f /var/webmin/miniserv.log"
echo "🔄 Restart:        systemctl restart webmin"
echo "🌐 Check port:     ss -tlnp | grep $new_port"

# Security recommendations
echo
print_status "🔒 Security Recommendations:"
echo "1. Change default Webmin password immediately"
echo "2. Keep Webmin updated: apt update && apt upgrade webmin"
echo "3. Consider using fail2ban for additional protection"
echo "4. Regularly check /var/webmin/miniserv.log"
echo "5. Use strong passwords for all Webmin users"

# Final test reminder
echo
print_warning "⚠️  IMPORTANT: Test Webmin access immediately:"
print_warning "   https://$(hostname -I | awk '{print $1}'):$new_port"
print_warning "   If you cannot connect, check firewall and certificate paths."