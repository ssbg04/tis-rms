/**
 * Lightweight in-memory IP rate limiters for auth, OTP, and OCR endpoints.
 * Protects against credential stuffing, OTP/email flooding, and OCR CPU abuse.
 */
const getClientIp = (req) => {
    const raw = req.headers['x-forwarded-for']?.split(',')[0]?.trim() || req.socket?.remoteAddress || 'unknown';
    const clean = raw.replace(/^::ffff:/, '');
    return clean === '::1' ? '127.0.0.1' : clean;
};

function createIpRateLimiter({
    windowMs = 15 * 60 * 1000,
    maxRequests = 15,
    label = 'requests',
} = {}) {
    const ipAttempts = new Map();

    // Periodic cleanup to prevent unbounded memory growth
    setInterval(() => {
        const now = Date.now();
        for (const [ip, entry] of ipAttempts.entries()) {
            if (now > entry.resetAt) {
                ipAttempts.delete(ip);
            }
        }
    }, windowMs).unref();

    return (req, res, next) => {
        const ip = getClientIp(req);
        const now = Date.now();
        let entry = ipAttempts.get(ip);

        if (!entry || now > entry.resetAt) {
            entry = { count: 1, resetAt: now + windowMs };
            ipAttempts.set(ip, entry);
            return next();
        }

        entry.count += 1;
        if (entry.count > maxRequests) {
            const secsLeft = Math.max(1, Math.ceil((entry.resetAt - now) / 1000));
            const minsLeft = Math.ceil(secsLeft / 60);
            res.set('Retry-After', String(secsLeft));
            return res.status(429).json({
                message: `Too many ${label} from this network. Please try again in ${minsLeft} minute${minsLeft === 1 ? '' : 's'}.`,
            });
        }

        return next();
    };
}

const loginRateLimiter = createIpRateLimiter({
    windowMs: 15 * 60 * 1000,
    maxRequests: 15,
    label: 'login attempts',
});

const otpRateLimiter = createIpRateLimiter({
    windowMs: 15 * 60 * 1000,
    maxRequests: 8,
    label: 'verification / OTP requests',
});

const ocrRateLimiter = createIpRateLimiter({
    windowMs: 10 * 60 * 1000,
    maxRequests: 30,
    label: 'OCR scan requests',
});

module.exports = {
    loginRateLimiter,
    otpRateLimiter,
    ocrRateLimiter,
    createIpRateLimiter,
    getClientIp,
};
