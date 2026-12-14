const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { Readable } = require('stream');

const GITHUB_LATEST_URL = 'https://api.github.com/repos/ssbg04/tis-rms/releases/latest';
const METADATA_TTL_MS = 10 * 60 * 1000; // 10 minutes
const SAFE_TAG_REGEX = /^[A-Za-z0-9._-]{1,64}$/;
const SAFE_ASSET_REGEX = /^[A-Za-z0-9._-]{1,180}$/;

const isBundled = path.basename(__dirname) === 'dist';
const UPLOADS_BASE = process.env.UPLOAD_PATH
    ? path.resolve(process.env.UPLOAD_PATH)
    : path.resolve(__dirname, isBundled ? '../uploads' : '../../uploads');
const UPDATES_CACHE_DIR = path.join(UPLOADS_BASE, 'updates_cache');

let cachedRelease = null;
let cachedAt = 0;
const inFlightDownloads = new Map();

function ensureCacheDir(tag) {
    const dir = path.join(UPDATES_CACHE_DIR, tag);
    fs.mkdirSync(dir, { recursive: true });
    return dir;
}

function readCachedSha256(filePath) {
    try {
        const shaPath = `${filePath}.sha256`;
        if (fs.existsSync(shaPath)) {
            const hash = fs.readFileSync(shaPath, 'utf8').trim();
            if (/^[a-f0-9]{64}$/i.test(hash)) return hash.toLowerCase();
        }
    } catch (_) {}
    return null;
}

async function computeFileSha256(filePath) {
    return new Promise((resolve, reject) => {
        const hash = crypto.createHash('sha256');
        const stream = fs.createReadStream(filePath);
        stream.on('data', (chunk) => hash.update(chunk));
        stream.on('end', () => resolve(hash.digest('hex')));
        stream.on('error', reject);
    });
}

function pruneOldReleaseCaches(keepTag) {
    try {
        if (!fs.existsSync(UPDATES_CACHE_DIR)) return;
        const entries = fs.readdirSync(UPDATES_CACHE_DIR, { withFileTypes: true });
        for (const entry of entries) {
            if (entry.isDirectory() && entry.name !== keepTag) {
                fs.rmSync(path.join(UPDATES_CACHE_DIR, entry.name), { recursive: true, force: true });
            }
        }
    } catch (err) {
        console.warn('[UpdateCache] Failed to prune old cached releases:', err.message);
    }
}

async function fetchLatestReleaseMetadata(forceRefresh = false) {
    const now = Date.now();
    if (!forceRefresh && cachedRelease && now - cachedAt < METADATA_TTL_MS) {
        return cachedRelease;
    }

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 12000);
    try {
        const response = await fetch(GITHUB_LATEST_URL, {
            headers: {
                Accept: 'application/vnd.github.v3+json',
                'User-Agent': 'TIS_RMS_Server',
            },
            signal: controller.signal,
        });

        if (!response.ok) {
            if (cachedRelease) return cachedRelease;
            throw new Error(`GitHub API responded with HTTP ${response.status}`);
        }

        const data = await response.json();
        cachedRelease = data;
        cachedAt = Date.now();
        return data;
    } finally {
        clearTimeout(timer);
    }
}

async function ensureAssetCached(tag, assetName, downloadUrl) {
    const cacheKey = `${tag}/${assetName}`;
    const dir = ensureCacheDir(tag);
    const targetPath = path.join(dir, assetName);

    if (fs.existsSync(targetPath)) {
        const existingSha = readCachedSha256(targetPath) || (await computeFileSha256(targetPath));
        try {
            fs.writeFileSync(`${targetPath}.sha256`, existingSha, 'utf8');
        } catch (_) {}
        return { filePath: targetPath, sha256: existingSha, cacheStatus: 'HIT' };
    }

    if (inFlightDownloads.has(cacheKey)) {
        const result = await inFlightDownloads.get(cacheKey);
        return { ...result, cacheStatus: 'HIT' };
    }

    const downloadPromise = (async () => {
        const tmpPath = `${targetPath}.${process.pid}.${Date.now()}.tmp`;
        const hash = crypto.createHash('sha256');
        const response = await fetch(downloadUrl, {
            headers: { 'User-Agent': 'TIS_RMS_Server' },
            redirect: 'follow',
        });

        if (!response.ok || !response.body) {
            throw new Error(`Upstream download failed with HTTP ${response.status}`);
        }

        const writeStream = fs.createWriteStream(tmpPath);
        const nodeStream = Readable.fromWeb(response.body);

        await new Promise((resolve, reject) => {
            nodeStream.on('data', (chunk) => hash.update(chunk));
            nodeStream.on('error', reject);
            writeStream.on('error', reject);
            writeStream.on('finish', resolve);
            nodeStream.pipe(writeStream);
        });

        const sha256 = hash.digest('hex');
        fs.renameSync(tmpPath, targetPath);
        fs.writeFileSync(`${targetPath}.sha256`, sha256, 'utf8');
        pruneOldReleaseCaches(tag);
        return { filePath: targetPath, sha256 };
    })().finally(() => {
        inFlightDownloads.delete(cacheKey);
    });

    inFlightDownloads.set(cacheKey, downloadPromise);
    const result = await downloadPromise;
    return { ...result, cacheStatus: 'MISS' };
}

// GET /api/updates/latest
exports.getLatestRelease = async (req, res) => {
    try {
        const forceRefresh = req.query.refresh === '1' || req.query.refresh === 'true';
        const release = await fetchLatestReleaseMetadata(forceRefresh);
        const tag = String(release.tag_name || '').trim();

        const enrichedAssets = (Array.isArray(release.assets) ? release.assets : []).map((asset) => {
            const name = String(asset.name || '').trim();
            const safeTag = SAFE_TAG_REGEX.test(tag);
            const safeName = SAFE_ASSET_REGEX.test(name);
            const localPath = safeTag && safeName ? path.join(UPDATES_CACHE_DIR, tag, name) : null;
            const isCached = Boolean(localPath && fs.existsSync(localPath));
            const sha256 = isCached ? readCachedSha256(localPath) : null;

            return {
                ...asset,
                lan_download_path:
                    safeTag && safeName
                        ? `/updates/download/${encodeURIComponent(tag)}/${encodeURIComponent(name)}`
                        : null,
                cached: isCached,
                sha256,
            };
        });

        return res.json({
            tag_name: release.tag_name,
            name: release.name,
            body: release.body,
            html_url: release.html_url,
            published_at: release.published_at,
            prerelease: release.prerelease,
            assets: enrichedAssets,
            source: 'lan_cache',
        });
    } catch (error) {
        return res.status(502).json({
            message: 'Failed to fetch latest release metadata',
            error: error.message,
        });
    }
};

// GET /api/updates/download/:tag/:assetName
exports.downloadCachedAsset = async (req, res) => {
    const rawTag = String(req.params.tag || '').trim();
    const rawName = path.basename(String(req.params.assetName || '').trim());

    if (!SAFE_TAG_REGEX.test(rawTag) || !SAFE_ASSET_REGEX.test(rawName)) {
        return res.status(400).json({ message: 'Invalid release tag or asset filename.' });
    }

    try {
        const release = await fetchLatestReleaseMetadata(false);
        const assets = Array.isArray(release.assets) ? release.assets : [];
        const matched = assets.find((a) => a && a.name === rawName);

        if (!matched || !matched.browser_download_url || String(release.tag_name || '').trim() !== rawTag) {
            return res.status(404).json({ message: 'Requested release asset not found.' });
        }

        const { filePath, sha256, cacheStatus } = await ensureAssetCached(
            rawTag,
            rawName,
            matched.browser_download_url
        );

        const stat = fs.statSync(filePath);
        res.setHeader('Content-Type', 'application/octet-stream');
        res.setHeader('Content-Length', stat.size);
        res.setHeader('Content-Disposition', `attachment; filename="${rawName}"`);
        res.setHeader('X-Update-Cache', cacheStatus);
        if (sha256) {
            res.setHeader('X-File-SHA256', sha256);
        }

        const stream = fs.createReadStream(filePath);
        stream.on('error', (err) => {
            if (!res.headersSent) {
                res.status(500).json({ message: 'Failed to stream update file', error: err.message });
            } else {
                res.destroy(err);
            }
        });
        return stream.pipe(res);
    } catch (error) {
        return res.status(502).json({
            message: 'Failed to retrieve update package',
            error: error.message,
        });
    }
};
