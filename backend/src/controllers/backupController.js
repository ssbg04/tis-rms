const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const archiver = require('archiver');
const unzipper = require('unzipper');
const Database = require('better-sqlite3');
const db = require('../config/db');

const MAX_LOCAL_SAFETY_BACKUPS = 5;

const INFO_FILE = path.resolve('./data/backup_info.json');
const LOGS_FILE = path.resolve('./data/backup_logs.txt');
const SCHEMA_VERSION = '2'; // bump when backup format changes

function createZipArchive(options = { zlib: { level: 6 } }) {
    if (typeof archiver === 'function') {
        return archiver('zip', options);
    }
    if (archiver && archiver.ZipArchive) {
        return new archiver.ZipArchive(options);
    }
    if (archiver && typeof archiver.default === 'function') {
        return archiver.default('zip', options);
    }
    throw new Error('Unsupported archiver format');
}

// ── Logging helpers ──────────────────────────────────────────────────────────
function logActivity(action) {
    const timestamp = new Date().toISOString();
    let info = {};
    if (fs.existsSync(INFO_FILE)) {
        try { info = JSON.parse(fs.readFileSync(INFO_FILE, 'utf8')); } catch (e) {}
    }
    if (action === 'backup') info.lastBackup = timestamp;
    if (action === 'restore') info.lastRestore = timestamp;
    fs.writeFileSync(INFO_FILE, JSON.stringify(info, null, 2));
    fs.appendFileSync(LOGS_FILE, `[${timestamp}] ${action.toUpperCase()} completed successfully.\n`);
}

function safeRemoveDirSync(dirPath) {
    if (!dirPath || !fs.existsSync(dirPath)) return;
    try { fs.rmSync(dirPath, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 }); }
    catch (e) { console.warn(`[Backup] Could not remove ${dirPath}: ${e.message}`); }
}

function safeRemoveFileSync(filePath) {
    if (!filePath || !fs.existsSync(filePath)) return;
    try { fs.unlinkSync(filePath); }
    catch (e) { console.warn(`[Backup] Could not remove ${filePath}: ${e.message}`); }
}

// ── SHA-256 checksum ──────────────────────────────────────────────────────────
function sha256File(filePath) {
    return new Promise((resolve, reject) => {
        const hash = crypto.createHash('sha256');
        const stream = fs.createReadStream(filePath);
        stream.on('data', (chunk) => hash.update(chunk));
        stream.on('end', () => resolve(hash.digest('hex')));
        stream.on('error', reject);
    });
}

// ── Validate SQLite magic bytes ───────────────────────────────────────────────
function isSqliteFile(filePath) {
    try {
        const fd = fs.openSync(filePath, 'r');
        const buffer = Buffer.alloc(16);
        fs.readSync(fd, buffer, 0, 16, 0);
        fs.closeSync(fd);
        return buffer.toString('utf8', 0, 15) === 'SQLite format 3';
    } catch (e) { return false; }
}

// ── Run SQLite PRAGMA integrity_check on a candidate DB file ──────────────────
function verifySqliteIntegrity(dbFilePath) {
    let probeDb = null;
    try {
        probeDb = new Database(dbFilePath, { readonly: true, fileMustExist: true });
        const rows = probeDb.pragma('integrity_check');
        if (!Array.isArray(rows) || rows.length === 0) {
            return { ok: false, reason: 'Empty integrity_check result.' };
        }
        const firstVal = rows[0]?.integrity_check;
        if (rows.length === 1 && String(firstVal).toLowerCase() === 'ok') {
            return { ok: true };
        }
        return { ok: false, reason: String(firstVal || 'Database corruption detected.') };
    } catch (err) {
        return { ok: false, reason: err.message || 'Unable to open SQLite database.' };
    } finally {
        try { probeDb?.close(); } catch (_) {}
    }
}

// ── Prune old local pre_restore_*.db safety backups (keep latest N) ───────────
function pruneOldSafetyBackups(dataDir, keepCount = MAX_LOCAL_SAFETY_BACKUPS) {
    try {
        if (!fs.existsSync(dataDir)) return;
        const files = fs.readdirSync(dataDir)
            .filter((name) => /^pre_restore_\d+\.db$/i.test(name))
            .map((name) => {
                const fullPath = path.join(dataDir, name);
                const stat = fs.statSync(fullPath);
                return { name, fullPath, mtimeMs: stat.mtimeMs };
            })
            .sort((a, b) => b.mtimeMs - a.mtimeMs);

        for (const stale of files.slice(keepCount)) {
            safeRemoveFileSync(stale.fullPath);
            console.log(`[Backup] Pruned old safety backup: ${stale.name}`);
        }
    } catch (err) {
        console.warn('[Backup] Failed pruning old safety backups:', err.message);
    }
}

// ── GET /api/backup/info ──────────────────────────────────────────────────────
exports.getBackupInfo = (req, res) => {
    let info = { lastBackup: null, lastRestore: null };
    if (fs.existsSync(INFO_FILE)) {
        try { info = JSON.parse(fs.readFileSync(INFO_FILE, 'utf8')); } catch (e) {}
    }
    res.json(info);
};

// ── GET /api/backup/download ──────────────────────────────────────────────────
exports.downloadBackup = async (req, res) => {
    const tempDbPath = path.resolve('./data', `temp_backup_${Date.now()}_tis_rms.db`);

    try {
        const dataDir = path.resolve('./data');
        if (!fs.existsSync(dataDir)) fs.mkdirSync(dataDir, { recursive: true });

        const dateStr = new Date().toISOString().split('T')[0];
        const zipFileName = `tis_rms_backup_${dateStr}.zip`;

        // 1. Online SQLite backup
        console.log('[Backup] Running online SQLite backup…');
        await db.backup(tempDbPath);

        // 2. Build manifest with checksums
        const dbChecksum = await sha256File(tempDbPath);

        const manifest = {
            schema_version: SCHEMA_VERSION,
            created_at: new Date().toISOString(),
            db_checksum_sha256: dbChecksum,
            includes: ['tis_rms.db', 'students/', 'templates/'],
        };

        // 3. Stream ZIP to response
        res.setHeader('Content-Disposition', `attachment; filename="${zipFileName}"`);
        res.setHeader('Content-Type', 'application/zip');

        const archive = createZipArchive({ zlib: { level: 6 } });
        archive.on('warning', (err) => {
            if (err.code !== 'ENOENT') throw err;
            console.warn('[Backup] archiver warning:', err.message);
        });
        archive.on('error', (err) => {
            console.error('[Backup] archiver error:', err);
            if (!res.headersSent) res.status(500).json({ message: 'Backup archive failed', error: err.message });
        });
        archive.pipe(res);

        // DB file
        archive.file(tempDbPath, { name: 'tis_rms.db' });

        // Students directory
        const studentsDir = process.env.STUDENT_DIR_ROOT
            ? path.resolve(process.env.STUDENT_DIR_ROOT)
            : path.resolve('./data/students');
        if (fs.existsSync(studentsDir)) {
            archive.directory(studentsDir, 'students');
        }

        // Templates directory
        const templatesDir = process.env.TEMPLATES_DIR
            ? path.resolve(process.env.TEMPLATES_DIR)
            : path.resolve('./data/templates');
        if (fs.existsSync(templatesDir)) {
            archive.directory(templatesDir, 'templates');
        }

        // Manifest
        archive.append(JSON.stringify(manifest, null, 2), { name: 'manifest.json' });

        await archive.finalize();

        // Cleanup temp DB after stream finishes
        res.on('finish', () => {
            safeRemoveFileSync(tempDbPath);
            pruneOldSafetyBackups(dataDir);
            logActivity('backup');
        });

    } catch (error) {
        safeRemoveFileSync(tempDbPath);
        console.error('[Backup] Download error:', error);
        if (!res.headersSent) {
            res.status(500).json({ message: 'Failed to generate backup', error: error.message });
        }
    }
};

// ── POST /api/backup/restore ──────────────────────────────────────────────────
exports.restoreBackup = async (req, res) => {
    let tempExtractDir = null;

    try {
        if (!req.file) return res.status(400).json({ message: 'No backup file provided.' });

        const filePath = req.file.path;
        const originalName = (req.file.originalname || '').toLowerCase();
        const isZip = originalName.endsWith('.zip');
        const isDb = originalName.endsWith('.db') || originalName.endsWith('.sqlite') || originalName.endsWith('.sqlite3');

        if (!isZip && !isDb) {
            safeRemoveFileSync(filePath);
            return res.status(400).json({ message: 'Invalid backup file. Provide a .zip backup (recommended) or a legacy .db file.' });
        }

        // ── Legacy DB-only restore ────────────────────────────────────────────
        if (isDb) {
            if (!isSqliteFile(filePath)) {
                safeRemoveFileSync(filePath);
                return res.status(400).json({ message: 'Invalid SQLite file.' });
            }
            const integrity = verifySqliteIntegrity(filePath);
            if (!integrity.ok) {
                safeRemoveFileSync(filePath);
                return res.status(400).json({
                    message: `Backup database failed SQLite integrity check: ${integrity.reason}`,
                });
            }
            console.log('[Backup] Legacy DB-only restore… (integrity_check OK)');
            const safetyPath = path.resolve('./data', `pre_restore_${Date.now()}.db`);
            await db.backup(safetyPath);
            pruneOldSafetyBackups(path.resolve('./data'));

            db.close();
            fs.copyFileSync(filePath, path.resolve('./data/tis_rms.db'));
            ['.db-wal', '.db-shm'].forEach(ext => {
                const p = path.resolve('./data/tis_rms' + ext);
                if (fs.existsSync(p)) safeRemoveFileSync(p);
            });
            safeRemoveFileSync(filePath);
            logActivity('restore');
            res.json({ success: true, message: 'Database restored (legacy mode — no file restore). Server will restart.', warning: 'Student and template files were not included in this backup.' });
            setTimeout(() => process.exit(0), 2000);
            return;
        }

        // ── ZIP restore ───────────────────────────────────────────────────────
        console.log('[Backup] ZIP restore started…');
        tempExtractDir = path.resolve('./data', `temp_restore_${Date.now()}`);
        fs.mkdirSync(tempExtractDir, { recursive: true });

        // 1. Extract safely with Zip Slip (path traversal) + Zip Bomb protection
        const MAX_EXTRACTED_BYTES = 2 * 1024 * 1024 * 1024; // 2 GB quota
        const MAX_ENTRY_COUNT = 50000;
        let totalExtractedBytes = 0;
        let entryCount = 0;
        const resolvedExtractRoot = path.resolve(tempExtractDir);

        const zipStream = fs.createReadStream(filePath).pipe(unzipper.Parse({ forceStream: true }));
        for await (const entry of zipStream) {
            entryCount++;
            if (entryCount > MAX_ENTRY_COUNT) {
                entry.autodrain();
                throw new Error('Archive exceeds maximum allowed entry count.');
            }

            const entryPath = entry.path;
            const destPath = path.resolve(resolvedExtractRoot, entryPath);

            // Prevent Zip Slip (writing outside tempExtractDir)
            if (destPath !== resolvedExtractRoot && !destPath.startsWith(resolvedExtractRoot + path.sep)) {
                entry.autodrain();
                throw new Error(`Security violation: invalid archive entry path "${entryPath}".`);
            }

            if (entry.type === 'Directory') {
                fs.mkdirSync(destPath, { recursive: true });
                entry.autodrain();
            } else {
                fs.mkdirSync(path.dirname(destPath), { recursive: true });
                await new Promise((resolve, reject) => {
                    const writeStream = fs.createWriteStream(destPath);
                    entry.on('data', (chunk) => {
                        totalExtractedBytes += chunk.length;
                        if (totalExtractedBytes > MAX_EXTRACTED_BYTES) {
                            writeStream.destroy();
                            entry.destroy(new Error('Archive exceeds 2 GB decompressed size limit (Zip Bomb protection).'));
                        }
                    });
                    entry.on('error', reject);
                    writeStream.on('error', reject);
                    writeStream.on('finish', resolve);
                    entry.pipe(writeStream);
                });
            }
        }

        // 2. Read + validate manifest
        const manifestPath = path.join(tempExtractDir, 'manifest.json');
        if (!fs.existsSync(manifestPath)) {
            safeRemoveDirSync(tempExtractDir);
            safeRemoveFileSync(filePath);
            return res.status(400).json({ message: 'Invalid backup: missing manifest.json.' });
        }
        const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
        console.log(`[Backup] Manifest: schema_version=${manifest.schema_version}, created_at=${manifest.created_at}`);

        // 3. Verify DB checksum
        const extractedDbPath = path.join(tempExtractDir, 'tis_rms.db');
        if (!fs.existsSync(extractedDbPath)) {
            safeRemoveDirSync(tempExtractDir);
            safeRemoveFileSync(filePath);
            return res.status(400).json({ message: 'Invalid backup: tis_rms.db not found in archive.' });
        }
        if (!isSqliteFile(extractedDbPath)) {
            safeRemoveDirSync(tempExtractDir);
            safeRemoveFileSync(filePath);
            return res.status(400).json({ message: 'Backup database file is not a valid SQLite file.' });
        }
        const integrity = verifySqliteIntegrity(extractedDbPath);
        if (!integrity.ok) {
            safeRemoveDirSync(tempExtractDir);
            safeRemoveFileSync(filePath);
            return res.status(400).json({
                message: `Backup database failed SQLite integrity check: ${integrity.reason}`,
            });
        }
        console.log('[Backup] SQLite PRAGMA integrity_check passed ✓');
        if (manifest.db_checksum_sha256) {
            const actualChecksum = await sha256File(extractedDbPath);
            if (actualChecksum !== manifest.db_checksum_sha256) {
                safeRemoveDirSync(tempExtractDir);
                safeRemoveFileSync(filePath);
                return res.status(400).json({ message: 'Backup integrity check failed: database checksum mismatch.' });
            }
            console.log('[Backup] DB checksum verified ✓');
        }

        // 4. Safety backup of current installation
        const safetyPath = path.resolve('./data', `pre_restore_${Date.now()}.db`);
        console.log(`[Backup] Creating safety backup → ${safetyPath}`);
        await db.backup(safetyPath);
        pruneOldSafetyBackups(path.resolve('./data'));

        // 5. Close DB + overwrite
        console.log('[Backup] Closing DB and restoring…');
        db.close();
        fs.copyFileSync(extractedDbPath, path.resolve('./data/tis_rms.db'));
        ['.db-wal', '.db-shm'].forEach(ext => {
            const p = path.resolve('./data/tis_rms' + ext);
            if (fs.existsSync(p)) safeRemoveFileSync(p);
        });

        // 6. Restore student files (merge)
        const extractedStudentsDir = path.join(tempExtractDir, 'students');
        if (fs.existsSync(extractedStudentsDir)) {
            const studentsDir = process.env.STUDENT_DIR_ROOT
                ? path.resolve(process.env.STUDENT_DIR_ROOT)
                : path.resolve('./data/students');
            console.log(`[Backup] Restoring student files → ${studentsDir}`);
            fs.cpSync(extractedStudentsDir, studentsDir, { recursive: true, force: true });
        }

        // 7. Restore template files (merge)
        const extractedTemplatesDir = path.join(tempExtractDir, 'templates');
        if (fs.existsSync(extractedTemplatesDir)) {
            const templatesDir = process.env.TEMPLATES_DIR
                ? path.resolve(process.env.TEMPLATES_DIR)
                : path.resolve('./data/templates');
            console.log(`[Backup] Restoring template files → ${templatesDir}`);
            fs.cpSync(extractedTemplatesDir, templatesDir, { recursive: true, force: true });
        }

        // 8. Cleanup
        safeRemoveDirSync(tempExtractDir);
        safeRemoveFileSync(filePath);

        logActivity('restore');

        res.json({ success: true, message: 'Backup restored successfully (DB + files). Server will restart.' });
        setTimeout(() => {
            console.log('[Backup] Restarting after restore…');
            process.exit(0);
        }, 2000);

    } catch (error) {
        console.error('[Backup] Restore error:', error);
        if (tempExtractDir) safeRemoveDirSync(tempExtractDir);
        if (req.file?.path && fs.existsSync(req.file.path)) safeRemoveFileSync(req.file.path);
        if (!res.headersSent) {
            res.status(500).json({ message: 'Failed to restore backup', error: error.message });
        }
    }
};
