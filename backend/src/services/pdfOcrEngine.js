'use strict';

const path = require('path');
const fs = require('fs');
const util = require('util');
const { execFile } = require('child_process');
const execFileAsync = util.promisify(execFile);
const { ocrQueue } = require('../utils/taskQueue');

function getCandidateBaseDirs() {
    return [
        path.join(__dirname, '..'),              // dist/index.js -> backend/app
        path.join(__dirname, '..', '..'),        // src/services -> backend/app
        path.join(__dirname, '..', '..', '..'),  // backend/
        process.cwd(),
        path.join(process.cwd(), 'app')
    ];
}

function findMutoolBinary() {
    const exeName = process.platform === 'win32' ? 'mutool.exe' : 'mutool';
    for (const dir of getCandidateBaseDirs()) {
        const candidates = [
            path.join(dir, 'mupdf', exeName),
            path.join(dir, 'bin', exeName),
            path.join(dir, exeName)
        ];
        for (const c of candidates) {
            if (fs.existsSync(c)) return c;
        }
    }
    return null;
}

function findRapidOcrSetup() {
    const exeName = process.platform === 'win32' ? 'RapidOcrOnnx.exe' : 'RapidOcrOnnx';
    for (const dir of getCandidateBaseDirs()) {
        const rapidDirs = [
            path.join(dir, 'rapidocr'),
            path.join(dir, 'bin', 'rapidocr')
        ];
        for (const rDir of rapidDirs) {
            const exePath = path.join(rDir, exeName);
            const modelsDir = path.join(rDir, 'models');
            if (fs.existsSync(exePath) && fs.existsSync(modelsDir)) {
                return { exePath, modelsDir };
            }
        }
    }
    return null;
}

async function runGhostscript(gsArgs, timeoutMs = 30000) {
    const opts = { timeout: timeoutMs };
    if (process.platform === 'win32') {
        try {
            return await execFileAsync('gswin64c', gsArgs, opts);
        } catch (err) {
            if (err.code === 'ENOENT') {
                try {
                    return await execFileAsync('gs', gsArgs, opts);
                } catch (_) {
                    return await execFileAsync('gswin32c', gsArgs, opts);
                }
            }
            throw err;
        }
    }
    return await execFileAsync('gs', gsArgs, opts);
}

/**
 * Renders a single PDF page to PNG.
 * Prefers MuPDF (mutool.exe, ~5x faster, ~12 MB) and falls back to Ghostscript if unavailable.
 */
async function renderPdfPageToPng(pdfPath, outputPngPath, dpi = 300, page = 1, timeoutMs = 30000) {
    return ocrQueue.run(async () => {
        const mutoolBin = findMutoolBinary();
        const mutoolCmd = mutoolBin || 'mutool';

        try {
            await execFileAsync(mutoolCmd, [
                'draw',
                '-o', outputPngPath,
                '-r', String(dpi),
                pdfPath,
                String(page)
            ], { timeout: timeoutMs });

            if (fs.existsSync(outputPngPath)) {
                return 'mupdf';
            }
        } catch (err) {
            if (err.code !== 'ENOENT') {
                console.warn('[pdfOcrEngine] mutool draw failed, falling back to Ghostscript:', err.message);
            }
        }

        const gsArgs = [
            '-dQUIET', '-dSAFER', '-dBATCH', '-dNOPAUSE', '-dNOPROMPT',
            '-sDEVICE=png16m',
            '-dTextAlphaBits=4', '-dGraphicsAlphaBits=4',
            `-r${dpi}`,
            `-dFirstPage=${page}`, `-dLastPage=${page}`,
            `-sOutputFile=${outputPngPath}`,
            pdfPath
        ];
        await runGhostscript(gsArgs, timeoutMs);
        return 'ghostscript';
    });
}

/**
 * Extracts embedded text from PDF pages (e.g. "1-2").
 * Prefers MuPDF (mutool draw -F txt) and falls back to Ghostscript txtwrite.
 */
async function extractPdfText(pdfPath, pages = '1-2', timeoutMs = 15000) {
    const tempDir = path.resolve('./uploads/temp_ocr/');
    if (!fs.existsSync(tempDir)) {
        fs.mkdirSync(tempDir, { recursive: true });
    }
    const tempTxtPath = path.join(tempDir, `pdf_txt_${Date.now()}_${Math.floor(Math.random() * 10000)}.txt`);

    try {
        const mutoolBin = findMutoolBinary();
        const mutoolCmd = mutoolBin || 'mutool';
        let extracted = false;

        try {
            await execFileAsync(mutoolCmd, [
                'draw',
                '-F', 'txt',
                '-o', tempTxtPath,
                pdfPath,
                pages
            ], { timeout: timeoutMs });
            if (fs.existsSync(tempTxtPath)) extracted = true;
        } catch (err) {
            if (err.code !== 'ENOENT') {
                console.warn('[pdfOcrEngine] mutool txt failed, falling back to Ghostscript:', err.message);
            }
        }

        if (!extracted) {
            const [firstPage, lastPage] = String(pages).includes('-')
                ? String(pages).split('-')
                : [String(pages), String(pages)];
            const gsArgs = [
                '-q', '-dNODISPLAY', '-dSAFER', '-dBATCH', '-dNOPAUSE', '-dNOPROMPT',
                `-dFirstPage=${firstPage}`, `-dLastPage=${lastPage}`,
                '-sDEVICE=txtwrite',
                `-sOutputFile=${tempTxtPath}`,
                pdfPath
            ];
            await runGhostscript(gsArgs, timeoutMs);
        }

        if (fs.existsSync(tempTxtPath)) {
            return fs.readFileSync(tempTxtPath, 'utf8').replace(/\x00/g, '').trim();
        }
        return '';
    } finally {
        if (fs.existsSync(tempTxtPath)) {
            try { fs.unlinkSync(tempTxtPath); } catch (_) {}
        }
    }
}

/**
 * Runs offline OCR on an image file.
 * Prefers RapidOCR PP-OCRv4 ONNX (~20 MB, higher accuracy on scans/tables) and falls back to Tesseract.
 */
async function runLocalOcr(imagePath) {
    return ocrQueue.run(async () => _runLocalOcrInternal(imagePath));
}

async function _runLocalOcrInternal(imagePath) {
    const rapid = findRapidOcrSetup();
    if (rapid) {
        const detFile = fs.existsSync(path.join(rapid.modelsDir, 'ch_PP-OCRv4_det_infer.onnx'))
            ? 'ch_PP-OCRv4_det_infer.onnx'
            : 'ch_PP-OCRv3_det_infer.onnx';
        const recFile = fs.existsSync(path.join(rapid.modelsDir, 'ch_PP-OCRv4_rec_infer.onnx'))
            ? 'ch_PP-OCRv4_rec_infer.onnx'
            : 'ch_PP-OCRv3_rec_infer.onnx';
        const clsFile = 'ch_ppocr_mobile_v2.0_cls_infer.onnx';
        const keysFile = 'ppocr_keys_v1.txt';

        const resultTxtPath = `${imagePath}-result.txt`;
        const resultImgPath = `${imagePath}-result.jpg`;

        try {
            const { stdout } = await execFileAsync(rapid.exePath, [
                '--models', rapid.modelsDir,
                '--det', detFile,
                '--cls', clsFile,
                '--rec', recFile,
                '--keys', keysFile,
                '--image', imagePath,
                '--numThread', '4',
                '--doAngle', '1',
                '--mostAngle', '1'
            ], {
                cwd: path.dirname(rapid.exePath),
                timeout: 45000,
                maxBuffer: 1024 * 1024 * 10
            });

            if (fs.existsSync(resultTxtPath)) {
                const rawTxt = fs.readFileSync(resultTxtPath, 'utf8');
                // RapidOcrOnnx result txt contains log lines + final recognized text lines
                const marker = '=====End=====';
                const idx = rawTxt.lastIndexOf(marker);
                const clean = idx >= 0 ? rawTxt.slice(idx + marker.length).trim() : rawTxt.trim();
                if (clean) return { text: clean, engine: 'rapidocr' };
            }

            // Fallback: extract text after FullDetectTime / strRes from stdout
            const lines = (stdout || '').split(/\r?\n/);
            const filtered = lines.filter(l =>
                l.trim() &&
                !l.startsWith('modelsPath=') &&
                !l.startsWith('model ') &&
                !l.startsWith('keys path=') &&
                !l.startsWith('imgDir=') &&
                !l.startsWith('=====') &&
                !l.startsWith('numThread(') &&
                !l.includes('Time=') &&
                !l.includes('dbNetTime') &&
                !l.includes('angleNetTime') &&
                !l.includes('crnnNetTime')
            );
            return { text: filtered.join('\n').trim(), engine: 'rapidocr' };
        } catch (err) {
            console.warn('[pdfOcrEngine] RapidOCR execution failed, falling back to Tesseract:', err.message);
        } finally {
            if (fs.existsSync(resultTxtPath)) { try { fs.unlinkSync(resultTxtPath); } catch (_) {} }
            if (fs.existsSync(resultImgPath)) { try { fs.unlinkSync(resultImgPath); } catch (_) {} }
        }
    }

    // Fallback: Native Tesseract
    const candidateTessDirs = getCandidateBaseDirs().map(d => path.join(d, 'tesseract', 'tessdata'));
    const defaultTessData = candidateTessDirs.find(p => fs.existsSync(p)) || candidateTessDirs[0];
    const tessEnv = {
        ...process.env,
        TESSDATA_PREFIX: process.env.TESSDATA_PREFIX || defaultTessData
    };
    const result = await execFileAsync('tesseract', [
        imagePath,
        'stdout',
        '-l', 'eng'
    ], { env: tessEnv, maxBuffer: 1024 * 1024 * 10 });

    return { text: result.stdout || '', engine: 'tesseract' };
}

module.exports = {
    renderPdfPageToPng,
    extractPdfText,
    runLocalOcr,
    findMutoolBinary,
    findRapidOcrSetup
};
