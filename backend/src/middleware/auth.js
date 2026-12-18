const crypto = require('crypto');
const jwt = require('jsonwebtoken');
require('dotenv').config();
const db = require('../config/db');

const authenticateToken = (req, res, next) => {
    const authHeader = req.headers['authorization'];
    let token = authHeader && authHeader.split(' ')[1];

    if (!token && req.query.token) {
        token = req.query.token;
    }

    if (!token || token === 'null' || token === 'undefined') {
        return res.status(401).json({ message: 'Authentication token required' });
    }

    jwt.verify(token, process.env.JWT_SECRET, (err, user) => {
        if (err) return res.status(403).json({ message: 'Invalid or expired token' });

        // Bypass database user check for Machine-to-Machine Server Manager tokens
        if (user && (user.isSystem === true || user.service === 'server-manager')) {
            req.user = {
                id: user.id || 'SYSTEM',
                username: user.username || 'server-manager',
                role: user.role || 'admin',
                is_active: 1,
                isSystem: true,
                service: 'server-manager'
            };
            return next();
        }

        try {
            const dbUser = db.prepare('SELECT id, username, role, is_active FROM users WHERE id = ?').get(user.id);
            if (!dbUser) {
                return res.status(401).json({ message: 'User account no longer exists.' });
            }
            if (dbUser.is_active === 0) {
                return res.status(403).json({
                    message: 'Your account has been deactivated. Access revoked.',
                    isDeactivated: true
                });
            }

            // Verify this JWT still belongs to an active (non-revoked) session in user_sessions
            const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
            const activeSession = db.prepare(
                'SELECT id FROM user_sessions WHERE user_id = ? AND token_hash = ?'
            ).get(dbUser.id, tokenHash);
            if (!activeSession) {
                return res.status(401).json({
                    message: 'This device has been signed out. Please sign in again.',
                    code: 'SESSION_REVOKED',
                    isRevoked: true
                });
            }

            req.tokenHash = tokenHash;
            req.user = { ...user, role: dbUser.role, is_active: dbUser.is_active };
            next();
        } catch (dbErr) {
            return res.status(500).json({ message: 'Authentication verification error', error: dbErr.message });
        }
    });
};

const authorizeRoles = (...roles) => {
    return (req, res, next) => {
        // Machine-to-Machine service token has full administrative authorization
        if (req.user?.isSystem === true || req.user?.service === 'server-manager' || req.user?.role === 'superadmin') {
            return next();
        }
        if (!roles.includes(req.user.role)) {
            return res.status(403).json({ message: 'Access denied: Insufficient permissions' });
        }
        next();
    };
};

const authenticateThumbnailToken = (req, res, next) => {
    const authHeader = req.headers['authorization'];
    let token = authHeader && authHeader.split(' ')[1];

    if (!token && req.query.token) {
        token = req.query.token;
    }

    if (!token || token === 'null' || token === 'undefined') {
        return res.status(401).json({ message: 'Authentication token required' });
    }

    jwt.verify(token, process.env.JWT_SECRET, (err, user) => {
        if (err) return res.status(403).json({ message: 'Invalid or expired token' });

        if (user && (user.isSystem === true || user.service === 'server-manager')) {
            req.user = {
                id: user.id || 'SYSTEM',
                username: user.username || 'server-manager',
                role: user.role || 'admin',
                is_active: 1,
                isSystem: true,
                service: 'server-manager'
            };
            return next();
        }

        try {
            const dbUser = db.prepare('SELECT id, username, role, is_active FROM users WHERE id = ?').get(user.id);
            if (!dbUser) {
                return res.status(401).json({ message: 'User account no longer exists.' });
            }
            if (dbUser.is_active === 0) {
                return res.status(403).json({
                    message: 'Your account has been deactivated. Access revoked.',
                    isDeactivated: true
                });
            }

            // Allow thumbnail fetch if exact token is active OR user currently has any active session
            // (prevents broken thumbnails when a client re-logs in and image widgets still hold the previous valid JWT).
            const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
            const activeSession =
                db.prepare('SELECT id FROM user_sessions WHERE user_id = ? AND token_hash = ?').get(dbUser.id, tokenHash) ||
                db.prepare('SELECT id FROM user_sessions WHERE user_id = ? LIMIT 1').get(dbUser.id);

            if (!activeSession) {
                return res.status(401).json({
                    message: 'This device has been signed out. Please sign in again.',
                    code: 'SESSION_REVOKED',
                    isRevoked: true
                });
            }

            req.tokenHash = tokenHash;
            req.user = { ...user, role: dbUser.role, is_active: dbUser.is_active };
            next();
        } catch (dbErr) {
            return res.status(500).json({ message: 'Authentication verification error', error: dbErr.message });
        }
    });
};

module.exports = { authenticateToken, authenticateThumbnailToken, authorizeRoles };
