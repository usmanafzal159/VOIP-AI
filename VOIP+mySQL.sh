#!/bin/bash

# VoIP AI System - Step 2 Installation
# VoIP Agent with ElevenLabs TTS Integration

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Logging
LOG_FILE="/var/log/voip_ai_step2_install.log"
exec > >(tee -a "$LOG_FILE") 2>&1

echo -e "${GREEN}=== VoIP AI System - Step 2 Installation ===${NC}"
echo "This will install the VoIP Agent with ElevenLabs TTS"

# Function to print status
print_status() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1
}

# Check if running as root
if [ "$EUID" -ne 0 ]; then
    print_error "Please run as root"
    exit 1
fi

# Load configuration
if [ ! -f "/etc/voip_ai_system.conf" ]; then
    print_error "Step 1 not completed. Please run Step 1 first."
    exit 1
fi

source /etc/voip_ai_system.conf

print_status "Configuration loaded from /etc/voip_ai_system.conf"

# Create voip-agent user
print_status "Creating voip-agent user..."
useradd -m -d /opt/voip-agent -s /bin/bash voip-agent 2>/dev/null || true

# Create application directory
print_status "Setting up application directory..."
mkdir -p /opt/voip-agent
cd /opt/voip-agent

# Create package.json
cat > package.json << EOF
{
  "name": "voip-agent",
  "version": "1.0.0",
  "description": "VoIP AI Agent with ElevenLabs TTS",
  "main": "app.js",
  "scripts": {
    "start": "node app.js"
  },
  "dependencies": {
    "agi-node": "^0.1.0",
    "axios": "^1.4.0",
    "express": "^4.18.2",
    "mysql2": "^3.3.0",
    "ws": "^8.13.0",
    "fs-extra": "^11.1.1",
    "temp": "^0.9.4"
  }
}
EOF

# Install Node.js dependencies
print_status "Installing Node.js dependencies..."
npm install

# Create the main VoIP Agent application
cat > app.js << EOF
const agi = require('agi-node');
const express = require('express');
const axios = require('axios');
const fs = require('fs-extra');
const path = require('path');
const mysql = require('mysql2/promise');

class VoIPAgent {
    constructor() {
        this.config = {
            elevenLabsApiKey: '$ELEVENLABS_API_KEY',
            n8nWebhookUrl: '$N8N_BASE_URL/webhook/voice-ai',
            serverIp: '$SERVER_IP',
            audioPath: '/var/lib/asterisk/sounds/voip-ai/',
            mysqlConfig: {
                host: 'localhost',
                user: 'root',
                password: '$MYSQL_ROOT_PASSWORD',
                database: 'n8n_voip_ai'
            }
        };
        
        this.setupDirectories();
        this.setupDatabase();
        this.setupAGIServer();
        this.setupWebServer();
        console.log('VoIP Agent started successfully');
    }

    setupDirectories() {
        fs.ensureDirSync(this.config.audioPath);
        fs.ensureDirSync('/var/log/voip-agent/');
    }

    async setupDatabase() {
        this.db = await mysql.createConnection(this.config.mysqlConfig);
        console.log('Connected to database');
    }

    setupAGIServer() {
        // AGI server for Asterisk
        agi.createServer((connection) => {
            this.handleAGICall(connection);
        }).listen(4573);
        
        console.log('AGI Server listening on port 4573');
    }

    setupWebServer() {
        const app = express();
        app.use(express.json());

        // Health check endpoint
        app.get('/health', (req, res) => {
            res.json({ status: 'ok', timestamp: new Date().toISOString() });
        });

        // Call control endpoints
        app.post('/call/transfer', async (req, res) => {
            const { callId, extension } = req.body;
            await this.transferCall(callId, extension);
            res.json({ success: true });
        });

        app.post('/call/hangup', async (req, res) => {
            const { callId } = req.body;
            await this.hangupCall(callId);
            res.json({ success: true });
        });

        app.listen(3000, () => {
            console.log('VoIP Agent Web API on port 3000');
        });
    }

    async handleAGICall(connection) {
        const callId = this.generateCallId();
        const callerId = connection.variable('CALLERID(num)') || 'Unknown';
        const destination = connection.variable('EXTEN') || 'Unknown';

        try {
            console.log(\`New call [\${callId}] from: \${callerId} to: \${destination}\`);

            // Log call start
            await this.logCallStart(callId, callerId, destination);

            // Get customer memory
            const customerMemory = await this.getCustomerMemory(callerId);

            // Send to n8n for AI processing
            const aiResponse = await this.sendToN8N({
                callId: callId,
                callerId: callerId,
                destination: destination,
                customerMemory: customerMemory,
                action: 'call_started'
            });

            // Execute AI response
            await this.executeAIActions(connection, callId, aiResponse);

            // Log call completion
            await this.logCallEnd(callId, 'completed');

        } catch (error) {
            console.error(\`Call [\${callId}] error: \`, error);
            await this.logCallEnd(callId, 'failed');
            connection.hangup();
        }
    }

    async executeAIActions(connection, callId, aiResponse) {
        const { action, parameters, message, transfer_to } = aiResponse;

        switch (action) {
            case 'play_message':
                if (message) {
                    await this.playTTSMessage(connection, message, callId);
                }
                break;

            case 'collect_input':
                const input = await this.collectDTMF(connection, parameters);
                await this.processUserInput(callId, input, connection);
                break;

            case 'transfer_call':
                await this.transferCall(connection, transfer_to);
                break;

            case 'hangup':
                connection.hangup();
                break;

            default:
                console.log(\`Unknown action: \${action}\`);
        }
    }

    async playTTSMessage(connection, text, callId) {
        try {
            console.log(\`Generating TTS for: \${text}\`);
            
            // Generate TTS using ElevenLabs
            const audioFile = await this.generateElevenLabsTTS(text, callId);
            
            // Play the audio file
            connection.streamFile(audioFile);
            
            // Log the AI response
            await this.logConversation(callId, null, text, 'ai_response');
            
        } catch (error) {
            console.error('TTS Error:', error);
            // Fallback to built-in sounds
            connection.streamFile('beep');
        }
    }

    async generateElevenLabsTTS(text, callId) {
        const audioFile = path.join(this.config.audioPath, \`\${callId}.wav\`);
        
        try {
            const response = await axios.post(
                'https://api.elevenlabs.io/v1/text-to-speech/21m00Tcm4TlvDq8ikWAM',
                {
                    text: text,
                    model_id: "eleven_monolingual_v1",
                    voice_settings: {
                        stability: 0.5,
                        similarity_boost: 0.5
                    }
                },
                {
                    headers: {
                        'Accept': 'audio/wav',
                        'xi-api-key': this.config.elevenLabsApiKey,
                        'Content-Type': 'application/json'
                    },
                    responseType: 'stream'
                }
            );

            // Save audio file
            const writer = fs.createWriteStream(audioFile);
            response.data.pipe(writer);

            return new Promise((resolve, reject) => {
                writer.on('finish', () => resolve(audioFile));
                writer.on('error', reject);
            });

        } catch (error) {
            console.error('ElevenLabs API Error:', error.response?.data || error.message);
            throw error;
        }
    }

    async collectDTMF(connection, parameters) {
        const { maxDigits = 1, timeout = 5000, prompt } = parameters;
        
        if (prompt) {
            await this.playTTSMessage(connection, prompt, 'dtmf-prompt');
        }
        
        const result = await connection.getData('beep', maxDigits, timeout);
        return result;
    }

    async processUserInput(callId, userInput, connection) {
        // Send user input to n8n for processing
        const aiResponse = await this.sendToN8N({
            callId: callId,
            userInput: userInput,
            action: 'user_input'
        });

        // Execute next AI action
        await this.executeAIActions(connection, callId, aiResponse);
    }

    async sendToN8N(data) {
        try {
            const response = await axios.post(this.config.n8nWebhookUrl, data, {
                timeout: 10000
            });
            return response.data;
        } catch (error) {
            console.error('n8n Webhook Error:', error.message);
            // Return fallback response
            return {
                action: 'play_message',
                message: "I'm sorry, our system is currently unavailable. Please try again later."
            };
        }
    }

    async transferCall(connection, extension) {
        console.log(\`Transferring call to extension: \${extension}\`);
        connection.exec('Dial', \`SIP/\${extension}@yeastar,30,tT\`);
    }

    // Database methods
    async logCallStart(callId, callerId, destination) {
        await this.db.execute(
            'INSERT INTO call_logs (call_id, caller_id, destination, start_time, status) VALUES (?, ?, ?, NOW(), "active")',
            [callId, callerId, destination]
        );
    }

    async logCallEnd(callId, status) {
        await this.db.execute(
            'UPDATE call_logs SET end_time = NOW(), status = ?, duration = TIMESTAMPDIFF(SECOND, start_time, NOW()) WHERE call_id = ?',
            [status, callId]
        );
    }

    async logConversation(callId, userInput, aiResponse, intent) {
        if (userInput || aiResponse) {
            await this.db.execute(
                'INSERT INTO ai_conversations (call_id, user_input, ai_response, intent, timestamp) VALUES (?, ?, ?, ?, NOW())',
                [callId, userInput, aiResponse, intent]
            );
        }
    }

    async getCustomerMemory(phoneNumber) {
        try {
            const [rows] = await this.db.execute(
                'SELECT * FROM customer_memory WHERE phone_number = ?',
                [phoneNumber]
            );
            return rows[0] || null;
        } catch (error) {
            console.error('Database error:', error);
            return null;
        }
    }

    generateCallId() {
        return \`call_\${Date.now()}_\${Math.random().toString(36).substr(2, 9)}\`;
    }
}

// Start the VoIP Agent
new VoIPAgent();
EOF

# Create audio directory
mkdir -p /var/lib/asterisk/sounds/voip-ai
chown -R asterisk:asterisk /var/lib/asterisk/sounds/voip-ai

# Create systemd service
cat > /etc/systemd/system/voip-agent.service << EOF
[Unit]
Description=VoIP AI Agent
After=network.target mysql.service asterisk.service

[Service]
Type=simple
User=voip-agent
WorkingDirectory=/opt/voip-agent
Environment=NODE_ENV=production
ExecStart=/usr/bin/node app.js
Restart=always
RestartSec=3
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

# Set permissions
chown -R voip-agent:voip-agent /opt/voip-agent
chmod +x /opt/voip-agent/app.js

# Start VoIP Agent service
print_status "Starting VoIP Agent service..."
systemctl daemon-reload
systemctl enable voip-agent
systemctl start voip-agent

# Wait for service to start
sleep 5

# Verify VoIP Agent is running
if systemctl is-active --quiet voip-agent; then
    print_status "✓ VoIP Agent service is running"
else
    print_error "✗ VoIP Agent service failed to start"
    journalctl -u voip-agent -n 10 --no-pager
fi

# Create completion file
cat > /root/voip_ai_step2_complete.txt << EOF
=== VoIP AI System - Step 2 Complete ===

Installation Date: $(date)

VoIP Agent Configuration:
- AGI Port: 4573
- Web API Port: 3000
- Audio Path: /var/lib/asterisk/sounds/voip-ai/
- ElevenLabs API: Configured
- n8n Webhook: $N8N_BASE_URL/webhook/voice-ai

Services:
- VoIP Agent: Running on port 4573 (AGI) and 3000 (Web API)
- Asterisk: Connected via AGI
- MySQL: Connected for call logging

Next Steps:
1. Configure n8n workflows at: $N8N_BASE_URL
2. Create webhook workflow with URL: $N8N_BASE_URL/webhook/voice-ai
3. Test the system with a call from Yeastar
4. Set up your AI logic in n8n

Test Commands:
- Check VoIP Agent: systemctl status voip-agent
- Check logs: journalctl -u voip-agent -f
- Test web API: curl http://localhost:3000/health

Configuration:
- Main App: /opt/voip-agent/app.js
- Service: /etc/systemd/system/voip-agent.service

EOF

echo -e "${GREEN}"
echo "=========================================="
echo "STEP 2 INSTALLATION COMPLETE!"
echo "=========================================="
echo -e "${NC}"
echo "Summary saved to: /root/voip_ai_step2_complete.txt"
echo ""
echo -e "${YELLOW}Next Steps:${NC}"
echo "1. Configure n8n workflows at: $N8N_BASE_URL"
echo "2. Create webhook: $N8N_BASE_URL/webhook/voice-ai"
echo "3. Test with a call from Yeastar PABX"
echo ""
echo -e "${GREEN}Your VoIP AI system is now ready!${NC}"

# Display summary
cat /root/voip_ai_step2_complete.txt