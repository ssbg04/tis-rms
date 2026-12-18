const express = require('express');
const router  = express.Router();
const studentController = require('../controllers/studentController');
const { authenticateToken, authorizeRoles } = require('../middleware/auth');
const { idempotencyMiddleware } = require('../middleware/idempotency');

const idempotency = idempotencyMiddleware();

// All routes require authentication
router.get('/',    authenticateToken, studentController.getAllStudents);
router.get('/:id', authenticateToken, studentController.getStudentById);

// Create / Update / Delete restricted to super_admin & admin
router.post('/',    authenticateToken, authorizeRoles('admin'), idempotency, studentController.createStudent);
router.post('/verify-lrns', authenticateToken, authorizeRoles('admin'), studentController.verifyLrns);
router.post('/bulk-enroll', authenticateToken, authorizeRoles('admin'), studentController.bulkEnrollStudents);
router.post('/bulk-ocr-import', authenticateToken, authorizeRoles('admin'), studentController.bulkCreateStudents);
router.put('/bulk-graduate', authenticateToken, authorizeRoles('admin'), studentController.bulkGraduate);
router.post('/bulk-status', authenticateToken, authorizeRoles('admin'), studentController.bulkStatusStudents);
router.put('/:id',  authenticateToken, authorizeRoles('admin', 'teacher'), studentController.updateStudent);
router.delete('/:id', authenticateToken, authorizeRoles('admin'), studentController.deleteStudent);

router.post('/:id/enrollments', authenticateToken, authorizeRoles('admin'), studentController.addEnrollment);
router.post('/:id/verify-enrollments', authenticateToken, authorizeRoles('admin'), studentController.verifyStudentEnrollments);
router.post('/:id/bulk-enrollments', authenticateToken, authorizeRoles('admin'), studentController.bulkAddStudentEnrollments);
router.put('/enrollments/:enrollmentId', authenticateToken, authorizeRoles('admin'), studentController.updateEnrollment);
router.delete('/enrollments/:enrollmentId', authenticateToken, authorizeRoles('admin'), studentController.deleteEnrollment);

router.get('/:id/activities', authenticateToken, studentController.getStudentActivities);

module.exports = router;
