process.env.TZ = 'Asia/Manila';
const express = require('express');
const http = require('http');
const cors = require('cors');
const morgan = require('morgan');
const path = require('path');
const fs = require('fs');
const os = require('os');
const zlib = require('zlib');
const crypto = require('crypto');
const db = require('./src/config/db');
const { initSocket } = require('./src/services/socketService');
require('dotenv').config({ path: path.join(__dirname, '.env'), override: true });
require('dotenv').config({ path: path.join(__dirname, '..', '.env'), override: true });

// ==========================================
// CROSS-PLATFORM SYSTEM SETUP (Ghostscript, Tesseract)
// ==========================================
const { setupSystemEnvironment } = require('./src/config/systemSetup');
setupSystemEnvironment();


const { initSchema } = require('./src/models/schema');
const authRoutes = require('./src/routes/auth');
const studentRoutes = require('./src/routes/students');
const documentRoutes = require('./src/routes/documents');
const dashboardRoutes = require('./src/routes/dashboard');
const setupRoutes = require('./src/routes/setup');
const userRoutes = require('./src/routes/users');
const reportsRoutes = require('./src/routes/reports');
const archivesRoutes = require('./src/routes/archives');
const folderRoutes = require('./src/routes/folders');
const requirementRoutes = require('./src/routes/requirements');
const ocrRoutes = require('./src/routes/ocr.routes.js');
const notificationRoutes = require('./src/routes/notifications');
const backupRoutes = require('./src/routes/backup');
const serverRoutes = require('./src/routes/server.routes');
const settingsRoutes = require('./src/routes/settings');
const templateRoutes = require('./src/routes/templates');
const updateRoutes = require('./src/routes/updates');

const app = express();
const server = http.createServer(app);
const PORT = process.env.PORT || 18484;

// Initialize Socket.IO Real-Time Server
initSocket(server);

// Initialize Database
initSchema();

// Middleware
const corsOrigins = (process.env.CORS_ORIGINS || '')
    .split(',')
    .map((origin) => origin.trim().toLowerCase())
    .filter(Boolean);

let publicHost = '';
try {
    if (process.env.PUBLIC_URL) publicHost = new URL(process.env.PUBLIC_URL).hostname.toLowerCase();
} catch (_) {}

function isAllowedDefaultOrigin(origin) {
    if (!origin) return true; // Native desktop/mobile/WPF clients
    try {
        const host = new URL(origin).hostname.toLowerCase();
        if (host === 'localhost' || host === '127.0.0.1' || host === '::1') return true;
        if (publicHost && (host === publicHost || host.endsWith('.' + publicHost))) return true;
        if (host === 'tisrms.de5.net' || host.endsWith('.tisrms.de5.net')) return true;
        if (host.endsWith('.trycloudflare.com')) return true;
        if (/^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[0-1])\.)/.test(host)) return true;
    } catch (_) {}
    return false;
}

app.use(cors({
    origin(origin, callback) {
        if (!origin) return callback(null, true);
        if (corsOrigins.length > 0) {
            if (corsOrigins.includes(origin.toLowerCase())) return callback(null, true);
        } else if (isAllowedDefaultOrigin(origin)) {
            return callback(null, true);
        }
        const err = new Error('Not allowed by CORS');
        err.status = 403;
        return callback(err);
    }
}));

const REQUEST_ID_PATTERN = /^[A-Za-z0-9._-]{1,128}$/;
app.use((req, res, next) => {
    const incomingId = typeof req.headers['x-request-id'] === 'string'
        ? req.headers['x-request-id'].trim()
        : '';
    const requestId = REQUEST_ID_PATTERN.test(incomingId)
        ? incomingId
        : crypto.randomUUID();
    req.requestId = requestId;
    res.setHeader('X-Request-Id', requestId);
    next();
});

app.use((req, res, next) => {
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('X-Frame-Options', 'DENY');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
    const forwardedProto = String(req.headers['x-forwarded-proto'] || '')
        .split(',')[0]
        .trim()
        .toLowerCase();
    if (req.secure || forwardedProto === 'https') {
        res.setHeader('Strict-Transport-Security', 'max-age=31536000; includeSubDomains');
    }
    next();
});
app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ extended: true, limit: '10mb' }));
app.use(morgan('dev'));

// Zero-dependency Gzip compression for JSON API responses > 1 KB
app.use((req, res, next) => {
    const accept = req.headers['accept-encoding'] || '';
    if (!accept.includes('gzip')) return next();

    const origJson = res.json.bind(res);
    res.json = (body) => {
        if (res.headersSent) return origJson(body);
        const jsonStr = JSON.stringify(body);
        if (!jsonStr || jsonStr.length < 1024) {
            return origJson(body);
        }
        zlib.gzip(Buffer.from(jsonStr, 'utf8'), (err, compressed) => {
            if (err || res.headersSent) return origJson(body);
            res.setHeader('Content-Type', 'application/json; charset=utf-8');
            res.setHeader('Content-Encoding', 'gzip');
            res.setHeader('Vary', 'Accept-Encoding');
            res.setHeader('Content-Length', compressed.length);
            res.end(compressed);
        });
        return res;
    };
    next();
});
const isBundled = path.basename(__dirname) === 'dist';
const uploadsDir = process.env.UPLOAD_PATH
    ? path.resolve(process.env.UPLOAD_PATH)
    : path.resolve(__dirname, isBundled ? '../uploads' : 'uploads');
app.use('/uploads', express.static(uploadsDir));

// Health & Readiness Probes
app.get('/healthz', (req, res) => {
    return res.status(200).json({
        status: 'ok',
        uptime: process.uptime(),
        timestamp: new Date().toISOString()
    });
});

app.get('/readyz', (req, res) => {
    let dbOk = false;
    let uploadsOk = false;

    try {
        db.prepare('SELECT 1').get();
        dbOk = true;
    } catch (_) {
        dbOk = false;
    }

    try {
        fs.accessSync(uploadsDir, fs.constants.W_OK);
        uploadsOk = true;
    } catch (_) {
        uploadsOk = false;
    }

    if (dbOk && uploadsOk) {
        return res.status(200).json({
            status: 'ready',
            db: 'ok',
            uploads: 'ok'
        });
    }

    return res.status(503).json({
        status: 'not_ready',
        db: dbOk ? 'ok' : 'error',
        uploads: uploadsOk ? 'ok' : 'error'
    });
});

// Routes
app.use('/api/auth', authRoutes);
app.use('/api/students', studentRoutes);
app.use('/api/documents', documentRoutes);
app.use('/api/dashboard', dashboardRoutes);
app.use('/api/setup', setupRoutes);
app.use('/api/users', userRoutes);
app.use('/api/reports', reportsRoutes);
app.use('/api/archives', archivesRoutes);
app.use('/api/folders', folderRoutes);
app.use('/api/requirements', requirementRoutes);
app.use('/api/ocr', ocrRoutes);
app.use('/api/notifications', notificationRoutes);
app.use('/api/backup', backupRoutes);
app.use('/api/server', serverRoutes);
app.use('/api/settings', settingsRoutes);
app.use('/api/templates', templateRoutes);
app.use('/api/updates', updateRoutes);

function getServerLanIps() {
    const ips = new Set();
    try {
        const nets = os.networkInterfaces();
        for (const [name, addrs] of Object.entries(nets)) {
            const lower = name.toLowerCase();
            if (
                lower.includes('virtualbox') ||
                lower.includes('vbox') ||
                lower.includes('vmware') ||
                lower.includes('wsl') ||
                lower.includes('bluetooth') ||
                lower.includes('vethernet') ||
                lower.includes('teredo') ||
                lower.includes('pseudo') ||
                lower.includes('tap') ||
                lower.includes('tun')
            ) {
                continue;
            }
            for (const addr of addrs || []) {
                if (addr.family !== 'IPv4' || addr.internal) continue;
                const ip = addr.address;
                if (ip.startsWith('127.') || ip.startsWith('169.254.') || ip.startsWith('192.168.56.')) continue;
                ips.add(ip);
            }
        }
    } catch (_) {}
    return Array.from(ips);
}

// ─── 1. API Domain Routes (/api/*) ─────────────────────────────────────────
// Base API endpoint for client applications and health probes
app.get('/api', (req, res) => {
    res.set('X-TIS-RMS', 'true');
    return res.status(200).json({
        status: 'online',
        service: 'TIS RMS API',
        message: 'TIS RMS API Server is operational',
        version: '1.0.0',
        endpoint: '/api',
        port: Number(PORT),
        lanIps: getServerLanIps(),
        timestamp: new Date().toISOString()
    });
});

// Any unmatched /api/* route returns clean JSON (prevents HTML format error in apps)
app.use('/api', (req, res) => {
    res.set('X-TIS-RMS', 'true');
    return res.status(404).json({
        success: false,
        error: 'Not Found',
        message: `API endpoint '${req.originalUrl}' does not exist.`,
        timestamp: new Date().toISOString()
    });
});

// ─── 2. Web / Browser Domain Routes (/) ────────────────────────────────────
// Browser visitors to root (/) receive the static 404-ish Cloudflare-style page
const staticHtmlPath = [
    path.join(__dirname, 'index.html'),
    path.join(__dirname, '..', 'index.html')
].find(p => fs.existsSync(p)) || path.join(__dirname, 'index.html');

app.get('/', (req, res) => {
    res.set('X-TIS-RMS', 'true');
    return res.status(200).sendFile(staticHtmlPath);
});

// All other non-API browser paths also serve the static 404-ish joke page (Express 5 safe catch-all)
app.use((req, res) => {
    res.set('X-TIS-RMS', 'true');
    return res.status(404).sendFile(staticHtmlPath);
});

// Global Express Error Handler (prevents unhandled errors from leaking stack traces or returning HTML)
app.use((err, req, res, next) => {
    console.error('[Express Error]', err && err.stack ? err.stack : err);
    if (res.headersSent) return next(err);
    const status = err.status || err.statusCode || (err.type === 'entity.parse.failed' ? 400 : 500);
    return res.status(status).json({
        success: false,
        error: err.name || 'Internal Server Error',
        message: status === 400 ? 'Invalid request payload.' : (err.message || 'An unexpected server error occurred.')
    });
});

server.listen(PORT, '0.0.0.0', () => {
    console.log(`Server running on port ${PORT} (0.0.0.0)`);
    // Run auto-graduation check on startup and daily
    try {
        const { checkAndRunAutoGraduation } = require('./src/services/autoGraduationService');
        checkAndRunAutoGraduation(1);
        setInterval(() => checkAndRunAutoGraduation(1), 24 * 60 * 60 * 1000);
    } catch (err) {
        console.error('Failed to start auto-graduation schedule:', err.message);
    }

    // Run auto-archiving check on startup, set precision timer, and check every 30 seconds
    try {
        const { checkAndRunAutoArchive, scheduleAutoArchiveTimer } = require('./src/services/autoArchiveService');
        checkAndRunAutoArchive(1);
        scheduleAutoArchiveTimer();
        setInterval(() => checkAndRunAutoArchive(1), 30 * 1000);
    } catch (err) {
        console.error('Failed to start auto-archiving schedule:', err.message);
    }

    // Run teacher document requirement due date reminders check on startup and hourly
    try {
        const { checkAndRunTeacherDueDateReminders } = require('./src/services/teacherReminderService');
        checkAndRunTeacherDueDateReminders();
        setInterval(() => checkAndRunTeacherDueDateReminders(), 60 * 60 * 1000);
    } catch (err) {
        console.error('Failed to start teacher reminder service:', err.message);
    }

    // Initialize Auto Cloudflare Tunnel activation when internet is connected
    try {
        const { startAutoTunnel } = require('./src/services/tunnelService');
        startAutoTunnel();
    } catch (err) {
        console.error('Failed to start auto tunnel service:', err.message);
    }

    // Initialize Password Reset Link Expiration Monitor
    try {
        const { startResetLinkMonitor } = require('./src/services/passwordResetMonitor');
        startResetLinkMonitor();
    } catch (err) {
        console.error('Failed to start password reset link monitor:', err.message);
    }

    // Initialize Firebase Cloud Messaging for Push Notifications
    try {
        require('./src/services/fcmService').init();
    } catch (err) {
        console.error('Failed to initialize FCM service:', err.message);
    }

    // Initialize UDP LAN Discovery Beacon Service (port 18485)
    try {
        const { startDiscoveryBeacon } = require('./src/services/discoveryService');
        startDiscoveryBeacon(PORT);
    } catch (err) {
        console.error('Failed to start UDP discovery beacon service:', err.message);
    }

    // Periodic SQLite WAL checkpoint & query planner optimization (every 6 hours)
    setInterval(() => {
        try {
            const db = require('./src/config/db');
            db.pragma('wal_checkpoint(PASSIVE)');
            db.pragma('optimize');
        } catch (err) {
            console.error('[SQLite Maintenance] Error:', err.message);
        }
    }, 6 * 60 * 60 * 1000).unref();
});

// Graceful Shutdown Handler (NSSM stop / Ctrl+C)
let isShuttingDown = false;
function gracefulShutdown(signal) {
    if (isShuttingDown) return;
    isShuttingDown = true;
    console.log(`[Shutdown] Received ${signal}. Closing services cleanly...`);

    try {
        const { stopTunnel } = require('./src/services/tunnelService');
        stopTunnel();
    } catch (_) {}

    server.close(() => {
        try {
            const db = require('./src/config/db');
            db.pragma('wal_checkpoint(TRUNCATE)');
            db.close();
            console.log('[Shutdown] SQLite WAL checkpointed and closed.');
        } catch (_) {}
        process.exit(0);
    });

    setTimeout(() => process.exit(0), 4000).unref();
}

process.on('SIGTERM', () => gracefulShutdown('SIGTERM'));
process.on('SIGINT', () => gracefulShutdown('SIGINT'));
