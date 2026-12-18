const express = require('express');
const router = express.Router();
const updateController = require('../controllers/updateController');

// Public LAN-cached update metadata & binary download (mirrors public GitHub Releases)
router.get('/latest', updateController.getLatestRelease);
router.get('/download/:tag/:assetName', updateController.downloadCachedAsset);

module.exports = router;
