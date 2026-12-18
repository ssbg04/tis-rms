const db = require('../config/db');
const fs = require('fs');
const path = require('path');
const { createNotification } = require('./notificationController');
const {
    emitStudentAdded,
    emitStudentUpdated,
    emitStudentDeleted,
} = require('../services/socketService');

// ============================================================
// HELPER — insert one row into activity_log
// ============================================================
const logActivity = (userId, action, entityType, entityId, description) => {
    if (!userId) return; // Skip if no user context
    try {
        db.prepare(`
            INSERT INTO activity_log (user_id, action, entity_type, entity_id, description) VALUES (?, ?, ?, ?, ?)
        `).run(userId, action, entityType, entityId, description);
    } catch (err) {
        console.error('logActivity error:', err.message);
    }
};

const getEnrollmentLogDesc = (academicYearId, gradeLevel, sectionId, lrn, studentName = '') => {
    const cleanLrn = lrn ? String(lrn).trim() : '';
    try {
        const ay = db.prepare('SELECT year_range FROM academic_years WHERE id = ?').get(academicYearId);
        const sec = db.prepare('SELECT name FROM sections WHERE id = ?').get(sectionId);
        const year = ay?.year_range || '';
        const secName = sec?.name || '';
        const gradeStr = String(gradeLevel).toLowerCase().startsWith('grade') ? gradeLevel : `Grade ${gradeLevel}`;

        const details = [year, gradeStr, secName].filter(Boolean).join(' - ');

        if (details) {
            return `Enrolled student ${cleanLrn} in ${details}`;
        }
        return `Enrolled student ${cleanLrn}`;
    } catch (err) {
        return `Enrolled student ${cleanLrn}`;
    }
};

function normalizeBirthDate(val) {
    if (!val) return null;
    const str = String(val).trim();
    if (!str) return null;
    if (/^\d{4,6}$/.test(str)) {
        const serial = parseInt(str, 10);
        if (serial > 10000 && serial < 80000) {
            const date = new Date(Math.round((serial - 25569) * 86400 * 1000));
            return date.toISOString().split('T')[0];
        }
    }
    const slash = str.match(/^(\d{1,2})[\/\-](\d{1,2})[\/\-](\d{2,4})$/);
    if (slash) {
        let m = parseInt(slash[1], 10);
        let d = parseInt(slash[2], 10);
        let y = parseInt(slash[3], 10);
        if (y < 100) y += (y <= 30 ? 2000 : 1900);
        if (m > 12 && d <= 12) {
            const tmp = m;
            m = d;
            d = tmp;
        }
        return `${y}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
    }
    const parsed = new Date(str);
    if (!isNaN(parsed.getTime())) {
        return parsed.toISOString().split('T')[0];
    }
    return str;
}

// ============================================================
// CONFIG — student directory root (configurable via .env)
// ============================================================
const STUDENT_DIR_ROOT = process.env.STUDENT_DIR_ROOT
    ? path.resolve(process.env.STUDENT_DIR_ROOT)
    : path.resolve(__dirname, '../../../data/students');

// ============================================================
// HELPER — sanitize a string for use in a folder name
// ============================================================
const sanitizeFolderName = (str) =>
    (str || '').replace(/[<>:"/\\|?*\x00-\x1F]/g, '').trim();

// ============================================================
// HELPER — validate LRN (exactly 12 digits)
// ============================================================
const isValidLRN = (lrn) => /^\d{12}$/.test((lrn || '').trim());

// ============================================================
// HELPER — check for duplicate student by Name (first, middle, last)
// ============================================================
const findDuplicateStudentByName = (firstName, middleName, lastName, excludeId = null) => {
    const fn = (firstName || '').trim();
    const mn = (middleName || '').trim();
    const ln = (lastName || '').trim();
    if (!fn || !ln) return null;
    let query = `
        SELECT id, lrn FROM students 
        WHERE LOWER(TRIM(first_name)) = LOWER(?) 
          AND LOWER(TRIM(COALESCE(middle_name, ''))) = LOWER(?) 
          AND LOWER(TRIM(last_name)) = LOWER(?)
    `;
    const params = [fn, mn, ln];
    if (excludeId) {
        query += ` AND id != ?`;
        params.push(excludeId);
    }
    return db.prepare(query).get(...params);
};

// ============================================================
// HELPER — parse start year from year_range string (e.g. "2025-2026" -> 2025)
const parseStartYear = (yr) => {
    if (!yr) return null;
    const m = String(yr).match(/\b(\d{4})\b/);
    return m ? parseInt(m[1], 10) : null;
};

// HELPER — validate enrollment progression (prevent downgrade and grade jumping across academic years)
// ============================================================
const validateEnrollmentProgression = (studentId, academicYearId, gradeLevel, excludeEnrollmentId = null) => {
    const targetAY = db.prepare('SELECT id, year_range FROM academic_years WHERE id = ?').get(academicYearId);
    if (!targetAY) {
        return { valid: false, message: 'Selected academic year does not exist.' };
    }

    const gLevel = parseInt(gradeLevel, 10);
    if (isNaN(gLevel) || gLevel <= 0) {
        return { valid: false, message: 'Invalid grade level.' };
    }

    let query = `
        SELECT e.id, e.grade_level, e.academic_year_id, ay.year_range, sec.name as section_name
        FROM enrollments e
        JOIN academic_years ay ON e.academic_year_id = ay.id
        LEFT JOIN sections sec ON e.section_id = sec.id
        WHERE e.student_id = ?
    `;
    const params = [studentId];
    if (excludeEnrollmentId) {
        query += ` AND e.id != ?`;
        params.push(excludeEnrollmentId);
    }

    const existingEnrollments = db.prepare(query).all(...params);
    const targetStartYear = parseStartYear(targetAY.year_range);

    for (const other of existingEnrollments) {
        // 1. Prevent multiple enrollments in the same academic year
        if (other.academic_year_id === targetAY.id || other.year_range === targetAY.year_range) {
            return {
                valid: false,
                message: `Cannot enroll student. This student is already enrolled in Grade ${other.grade_level}${other.section_name ? ` - ${other.section_name}` : ''} for S.Y. ${other.year_range}.`,
            };
        }

        const otherStartYear = parseStartYear(other.year_range);

        // 2. Chronological comparison based on year_range (e.g. "2023-2024" vs "2024-2025")
        // If other is earlier than target
        if (other.year_range < targetAY.year_range) {
            if (gLevel < other.grade_level) {
                return {
                    valid: false,
                    message: `Cannot enroll student in Grade ${gLevel} for S.Y. ${targetAY.year_range}. The student was already enrolled in Grade ${other.grade_level}${other.section_name ? ` - ${other.section_name}` : ''} in earlier S.Y. ${other.year_range}. Downgrading grade levels across academic years is not allowed.`,
                };
            }

            // Cannot jump grade levels across academic year chronology (e.g. Grade 7 2025-2026 to Grade 12 2026-2027)
            if (targetStartYear !== null && otherStartYear !== null) {
                const yearDiff = targetStartYear - otherStartYear;
                if (yearDiff > 0) {
                    const gradeDiff = gLevel - other.grade_level;
                    if (gradeDiff > yearDiff) {
                        return {
                            valid: false,
                            message: `Cannot enroll student in Grade ${gLevel} for S.Y. ${targetAY.year_range}. Progression error: Student was enrolled in Grade ${other.grade_level}${other.section_name ? ` - ${other.section_name}` : ''} in S.Y. ${other.year_range}. Cannot jump ${gradeDiff} grade levels in ${yearDiff} academic year(s) (maximum allowed grade is Grade ${other.grade_level + yearDiff}).`,
                        };
                    }
                }
            }
        }

        // If other is later/subsequent than target
        if (other.year_range > targetAY.year_range) {
            if (gLevel > other.grade_level) {
                return {
                    valid: false,
                    message: `Cannot enroll student in Grade ${gLevel} for S.Y. ${targetAY.year_range}. The student is already enrolled in Grade ${other.grade_level}${other.section_name ? ` - ${other.section_name}` : ''} in subsequent S.Y. ${other.year_range}. Downgrading grade levels across academic years is not allowed.`,
                };
            }

            // Cannot jump grade levels looking backwards
            if (targetStartYear !== null && otherStartYear !== null) {
                const yearDiff = otherStartYear - targetStartYear;
                if (yearDiff > 0) {
                    const gradeDiff = other.grade_level - gLevel;
                    if (gradeDiff > yearDiff) {
                        return {
                            valid: false,
                            message: `Cannot enroll student in Grade ${gLevel} for S.Y. ${targetAY.year_range}. Progression error: Student is enrolled in Grade ${other.grade_level}${other.section_name ? ` - ${other.section_name}` : ''} in subsequent S.Y. ${other.year_range}. Cannot jump ${gradeDiff} grade levels in ${yearDiff} academic year(s) (minimum allowed grade for S.Y. ${targetAY.year_range} is Grade ${other.grade_level - yearDiff}).`,
                        };
                    }
                }
            }
        }
    }

    return { valid: true, targetAY };
};

// ============================================================
// GET /api/students — paginated, searchable, filterable
// ============================================================
exports.getAllStudents = (req, res) => {
    const {
        search = '',
        page = 1,
        limit = 20,
        gradeLevel = '',   // e.g. "7", "8", ... "12"
        status = '',       // e.g. "Enrolled"
        section = '',
        schoolYear = '',
        is4ps = '',        // "true" or "false"
        lrn = '',
        sortBy = '',       // 'lrn', 'name', 'grade_section'
        sortOrder = 'asc', // 'asc', 'desc'
    } = req.query;

    const pageNum  = Math.max(1, parseInt(page));
    const limitNum = Math.min(100, Math.max(1, parseInt(limit)));
    const offset   = (pageNum - 1) * limitNum;

    const isTeacher = req.user?.role?.toLowerCase() === 'teacher';
    const teacherId = req.user?.id;

    try {
        // ---- Build WHERE clauses ----
        const conditions  = [];
        const whereParams = [];  // binds for WHERE clause only

        if (search.trim()) {
            const like = `%${search.trim().split('').join('%' )}%`;
            conditions.push(`(s.lrn LIKE ? OR s.first_name LIKE ? OR s.last_name LIKE ? OR s.middle_name LIKE ?)`);
            whereParams.push(like, like, like, like);
        }

        if (status.trim()) {
            conditions.push(`s.status = ?`);
            whereParams.push(status.trim());
        }

        if (lrn.trim()) {
            conditions.push(`s.lrn LIKE ?`);
            whereParams.push(`%${lrn.trim()}%`);
        }

        if (is4ps === 'true') {
            conditions.push(`s.is_4ps = 1`);
        } else if (is4ps === 'false') {
            conditions.push(`s.is_4ps = 0`);
        }

        // Resolve target school year filter (if explicitly passed)
        const filterYearRange = (schoolYear && schoolYear.trim()) ? schoolYear.trim() : '';

        // grade_level lives in enrollments.
        // When schoolYear is specified we must join on the enrollment IN that year
        // (not just the globally-latest enrollment), otherwise students whose newest
        // enrollment is in a different year are silently excluded.
        const needsEnrollmentJoin = gradeLevel.trim() || section.trim() || filterYearRange;

        let enrollmentJoin  = '';
        const enrollJoinParams = []; // binds consumed by the enrollment JOIN subquery

        if (needsEnrollmentJoin) {
            enrollmentJoin = `
               JOIN enrollments e_latest ON e_latest.student_id = s.id
               AND e_latest.id = (
                   SELECT e.id FROM enrollments e
                   JOIN academic_years ay_inner ON e.academic_year_id = ay_inner.id
                   WHERE e.student_id = s.id
                     ${filterYearRange ? 'AND ay_inner.year_range = ?' : 'AND LOWER(ay_inner.status) = \'active\''}
                   ORDER BY e.grade_level DESC, e.id DESC LIMIT 1
               )
               LEFT JOIN sections sec ON sec.id = e_latest.section_id
               JOIN academic_years ay ON ay.id = e_latest.academic_year_id`;
            if (filterYearRange) {
                enrollJoinParams.push(filterYearRange);
            }
        }

                if (gradeLevel.trim()) {
            const gradeMatch = gradeLevel.trim().match(/\d+/);
            if (gradeMatch) {
                conditions.push(`e_latest.grade_level = ?`);
                whereParams.push(parseInt(gradeMatch[0]));
            }
        }
        if (section.trim()) {
            conditions.push(`sec.name = ?`);
            whereParams.push(section.trim());
        }
        // schoolYear is handled inside the JOIN subquery (enrollJoinParams), not WHERE.

        // ---- Teacher section scoping ----
        const teacherJoin       = isTeacher
            ? `JOIN enrollments e_teacher ON e_teacher.student_id = s.id
               AND e_teacher.section_id IN (SELECT section_id FROM teacher_sections WHERE teacher_id = ?)`
            : '';
        const teacherJoinParams = isTeacher ? [teacherId] : [];

        const whereClause = conditions.length ? `WHERE ${conditions.join(' AND ')}` : '';

        // SQL param order: teacherJoinParams → enrollJoinParams → whereParams
        const buildParams = (...extras) =>
            [...teacherJoinParams, ...enrollJoinParams, ...whereParams, ...extras];

        // ---- Count query ----
        const countSql = `
            SELECT COUNT(DISTINCT s.id) as total
            FROM students s
            ${teacherJoin}
            ${enrollmentJoin}
            ${whereClause}
        `;
        const total = db.prepare(countSql).get(buildParams()).total;

        const orderDir = (sortOrder || '').toLowerCase() === 'desc' ? 'DESC' : 'ASC';
        let orderByClause = `ORDER BY s.last_name ASC, s.first_name ASC`;
        if (sortBy === 'lrn') {
            orderByClause = `ORDER BY s.lrn ${orderDir}, s.last_name ASC, s.first_name ASC`;
        } else if (sortBy === 'name') {
            orderByClause = `ORDER BY s.last_name ${orderDir}, s.first_name ${orderDir}`;
        } else if (sortBy === 'grade_section') {
            orderByClause = `ORDER BY latest_grade_level ${orderDir}, latest_section ${orderDir}, s.last_name ASC, s.first_name ASC`;
        } else if (sortBy === 'doc_status') {
            orderByClause = `ORDER BY missing_count ${orderDir}, s.last_name ASC, s.first_name ASC`;
        }

        // ---- Fetch query ----
        const fetchSql = `
            SELECT DISTINCT
                s.id, s.lrn, s.first_name, s.middle_name, s.last_name,
                s.extension, s.sex, s.birth_date, s.status, s.is_4ps, s.created_at,
                (
                    SELECT e.grade_level FROM enrollments e
                    JOIN academic_years ay_inner ON e.academic_year_id = ay_inner.id
                    WHERE e.student_id = s.id
                      ${filterYearRange ? `AND ay_inner.year_range = '${filterYearRange.replace(/'/g, "''")}'` : ''}
                    ORDER BY e.grade_level DESC, ay_inner.year_range DESC, e.id DESC LIMIT 1
                ) as latest_grade_level,
                (
                    SELECT sec.name FROM enrollments enr
                    JOIN sections sec ON sec.id = enr.section_id
                    JOIN academic_years ay_inner ON enr.academic_year_id = ay_inner.id
                    WHERE enr.student_id = s.id
                      ${filterYearRange ? `AND ay_inner.year_range = '${filterYearRange.replace(/'/g, "''")}'` : ''}
                    ORDER BY enr.grade_level DESC, ay_inner.year_range DESC, enr.id DESC LIMIT 1
                ) as latest_section,
                (
                    SELECT COUNT(*)
                    FROM document_requirements dr
                    WHERE dr.is_mandatory = 1
                      AND dr.is_enabled = 1
                      AND dr.category IN (
                          SELECT DISTINCT CASE WHEN grade_level <= 10 THEN 'JHS' ELSE 'SHS' END
                          FROM enrollments WHERE student_id = s.id
                      )
                      AND dr.id NOT IN (
                          SELECT requirement_id FROM documents
                          WHERE student_id = s.id 
                            AND (status = 'Completed' OR (status = 'Archived' AND s.status != 'Enrolled'))
                            AND requirement_id IS NOT NULL AND deleted_at IS NULL
                      )
                ) as missing_count
            FROM students s
            ${teacherJoin}
            ${enrollmentJoin}
            ${whereClause}
            ${orderByClause}
            LIMIT ? OFFSET ?
        `;

        const students = db.prepare(fetchSql).all(buildParams(limitNum, offset));

        // ---- Attach missingDocumentsCount badge ----
        const studentsWithBadges = students.map(student => {
            // 1. Get total mandatory documents required for this student's grade level(s)
            const totalDocs = db.prepare(`
                SELECT COUNT(*) as count
                FROM document_requirements dr
                WHERE dr.is_mandatory = 1
                  AND dr.is_enabled = 1
                  AND dr.category IN (
                      SELECT DISTINCT CASE WHEN grade_level <= 10 THEN 'JHS' ELSE 'SHS' END
                      FROM enrollments WHERE student_id = ?
                  )
            `).get(student.id)?.count ?? 0;

            // 2. Get missing documents
            const missingDocsQuery = db.prepare(`
                SELECT dr.name, dr.category
                FROM document_requirements dr
                WHERE dr.is_mandatory = 1
                  AND dr.is_enabled = 1
                  AND dr.category IN (
                      SELECT DISTINCT CASE WHEN grade_level <= 10 THEN 'JHS' ELSE 'SHS' END
                      FROM enrollments WHERE student_id = ?
                  )
                  AND dr.id NOT IN (
                      SELECT requirement_id FROM documents
                      WHERE student_id = ? 
                        AND (status = 'Completed' OR (status = 'Archived' AND ? != 'Enrolled'))
                        AND requirement_id IS NOT NULL AND deleted_at IS NULL
                  )
            `).all(student.id, student.id, student.status);
            
            const missingDocsCount = missingDocsQuery.length;
            const missingDocsNames = missingDocsQuery.map(d => `[${d.category}] ${d.name}`);

            return { 
                ...student, 
                missingDocumentsCount: missingDocsCount, 
                totalDocumentsCount: totalDocs,
                missingDocuments: missingDocsNames
            };
        });

        res.json({
            students: studentsWithBadges,
            pagination: {
                total,
                page:       pageNum,
                limit:      limitNum,
                totalPages: Math.ceil(total / limitNum),
            },
        });
    } catch (error) {
        console.error('getAllStudents error:', error);
        res.status(500).json({ message: 'Failed to fetch students', error: error.message });
    }
};

// ============================================================
// GET /api/students/:id — single student with enrollments
// ============================================================
exports.getStudentById = (req, res) => {
    try {
        const studentId = req.params.id;
        const isTeacher = req.user?.role?.toLowerCase() === 'teacher';
        if (isTeacher) {
            const hasAccess = db.prepare(`
                SELECT 1 FROM enrollments e
                JOIN teacher_sections ts ON e.section_id = ts.section_id
                WHERE e.student_id = ? AND ts.teacher_id = ?
            `).get(studentId, req.user.id);
            if (!hasAccess) {
                return res.status(403).json({ message: "Access denied to this student's details." });
            }
        }

        const student = db.prepare('SELECT * FROM students WHERE id = ?').get(studentId);
        if (!student) return res.status(404).json({ message: 'Student not found' });

        const enrollments = db.prepare(`
            SELECT e.*, ay.year_range, sec.name as section_name
            FROM enrollments e
            JOIN academic_years ay ON e.academic_year_id = ay.id
            JOIN sections sec       ON e.section_id = sec.id
            WHERE e.student_id = ?
            ORDER BY ay.year_range ASC, e.grade_level ASC, e.id ASC
        `).all(student.id);

        res.json({ ...student, enrollments });
    } catch (error) {
        console.error('getStudentById error:', error);
        res.status(500).json({ message: 'Failed to fetch student details', error: error.message });
    }
};

// ============================================================
// POST /api/students — create + auto-create directory & enrollment
// ============================================================
exports.createStudent = (req, res) => {
    let { lrn, firstName, middleName, lastName, extension, sex, birthDate, academicYearId, gradeLevel, sectionId, trackStrand, is4ps } = req.body;
    birthDate = normalizeBirthDate(birthDate);

    // ---- Server-side validation ----
    const errors = [];
    if (!lrn || !isValidLRN(lrn))           errors.push('LRN must be exactly 12 digits.');
    if (!firstName || !firstName.trim())     errors.push('First name is required.');
    if (!lastName  || !lastName.trim())      errors.push('Last name is required.');
    if (!sex       || !['Male', 'Female'].includes(sex)) errors.push('Sex must be Male or Female.');
    if (birthDate) {
        const dob = new Date(birthDate);
        if (isNaN(dob.getTime()))            errors.push('Invalid date of birth format.');
        else if (dob > new Date())           errors.push('Date of birth cannot be in the future.');
    }
    if (!academicYearId)                     errors.push('Academic year is required.');
    if (!gradeLevel)                         errors.push('Grade level is required.');
    if (!sectionId)                          errors.push('Section is required.');

    if (errors.length) return res.status(400).json({ message: errors[0], errors });

    // ---- Duplicate LRN check ----
    const existing = db.prepare('SELECT id FROM students WHERE lrn = ?').get(lrn.trim());
    if (existing) return res.status(409).json({ message: `A student with LRN ${lrn} already exists.` });

    const fnUpper = firstName.trim().toUpperCase();
    const mnUpper = middleName?.trim() ? middleName.trim().toUpperCase() : null;
    const lnUpper = lastName.trim().toUpperCase();
    const extUpper = extension?.trim() ? extension.trim().toUpperCase() : null;

    // ---- Duplicate Name check ----
    const existingByName = findDuplicateStudentByName(fnUpper, mnUpper, lnUpper);
    if (existingByName) {
        const fullName = [fnUpper, mnUpper, lnUpper].filter(Boolean).join(' ');
        return res.status(409).json({
            message: `A student named "${fullName}" already exists (LRN: ${existingByName.lrn}).`
        });
    }

    try {
        // ---- Insert in transaction ----
        const insertResult = db.transaction(() => {
            const result = db.prepare(`
                INSERT INTO students (lrn, first_name, middle_name, last_name, extension, sex, birth_date, is_4ps)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            `).run(
                lrn.trim(),
                fnUpper,
                mnUpper,
                lnUpper,
                extUpper,
                sex,
                birthDate || null,
                is4ps ? 1 : 0
            );

            const newId = result.lastInsertRowid;

            // Automatically create enrollment record
            const enrRes = db.prepare(`
                INSERT INTO enrollments (student_id, academic_year_id, section_id, grade_level, track_strand)
                VALUES (?, ?, ?, ?, ?)
            `).run(newId, academicYearId, sectionId, gradeLevel, trackStrand || null);
            logActivity(req.user?.id, 'CREATE', 'enrollment', enrRes.lastInsertRowid, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn.trim()));

            return result;
        })();

        const newId = insertResult.lastInsertRowid;

        // ---- Auto-create student directory ----
        const folderName = `${sanitizeFolderName(lastName)}_${sanitizeFolderName(firstName)}_${lrn.trim()}`;
        const studentDir = path.join(STUDENT_DIR_ROOT, folderName);
        if (!fs.existsSync(studentDir)) {
            fs.mkdirSync(studentDir, { recursive: true });
        }

        // ---- Auto-create folder record in database ----
        try {
            db.prepare(`
                INSERT INTO document_folders (name, student_id, category, created_by)
                VALUES (?, ?, 'root', ?)
            `).run(folderName, newId, req.user?.id || null);
        } catch (folderError) {
            console.error('Warning: Failed to create folder record:', folderError.message);
        }

        logActivity(req.user?.id, 'CREATE', 'student', newId, `Created student ${firstName.trim()} ${lastName.trim()} (LRN: ${lrn.trim()})`);

        createNotification(null, 'Student Created', `New student ${firstName} ${lastName} (LRN: ${lrn.trim()}) has been enrolled.`, 'student', 'student', newId);
        emitStudentAdded({ id: newId, lrn: lrn.trim(), firstName, lastName });

        res.status(201).json({
            id: newId,
            message: 'Student created successfully',
            directoryPath: studentDir,
        });
    } catch (error) {
        console.error('createStudent error:', error);
        if (error.message && error.message.includes('UNIQUE')) {
            return res.status(409).json({ message: `A student with LRN ${lrn} already exists.` });
        }
        res.status(500).json({ message: 'Failed to create student', error: error.message });
    }
};

// ============================================================
// PUT /api/students/bulk-graduate — Update multiple students to Graduated
// ============================================================
exports.bulkGraduate = (req, res) => {
    const { studentIds } = req.body;

    if (!Array.isArray(studentIds) || studentIds.length === 0) {
        return res.status(400).json({ message: 'No student IDs provided' });
    }

    try {
        // Query for only Grade 10 and Grade 12 students in their latest enrollment
        const eligibleStudents = db.prepare(`
            SELECT s.id, s.first_name, s.last_name, s.lrn
            FROM students s
            JOIN enrollments e ON s.id = e.student_id
            JOIN academic_years ay ON e.academic_year_id = ay.id
            WHERE s.id IN (${studentIds.map(() => '?').join(',')})
              AND NOT EXISTS (
                  SELECT 1
                  FROM enrollments e2
                  JOIN academic_years ay2 ON e2.academic_year_id = ay2.id
                  WHERE e2.student_id = s.id
                    AND ay2.year_range > ay.year_range
              )
              AND e.grade_level IN (10, 12)
        `).all(...studentIds);

        const graduatedStudents = [];
        let count = 0;

        if (eligibleStudents.length > 0) {
            const updateStmt = db.prepare(`UPDATE students SET status = 'Graduated' WHERE id = ?`);
            const archiveDocsStmt = db.prepare(`UPDATE documents SET status = 'Archived' WHERE student_id = ? AND deleted_at IS NULL`);
            const updateMany = db.transaction((rows) => {
                let cnt = 0;
                for (const st of rows) {
                    const info = updateStmt.run(st.id);
                    if (info.changes > 0) {
                        archiveDocsStmt.run(st.id);
                        graduatedStudents.push(st);
                        cnt++;
                    }
                }
                return cnt;
            });
            count = updateMany(eligibleStudents);
        }

        // Log activity and notify admins if any graduated
        if (count > 0) {
            const formatStudent = (s) => `${[s.first_name, s.last_name].filter(Boolean).join(' ') || 'Student'} (${s.lrn})`;
            const studentListText = graduatedStudents.map(s => `• ${formatStudent(s)}`).join('\n');
            const bulkDesc = graduatedStudents.length > 1
                ? `Bulk graduated ${graduatedStudents.length} students:\n${studentListText}`
                : `Graduated 1 student: ${formatStudent(graduatedStudents[0])}`;
            logActivity(req.user?.id, 'UPDATE', 'student', null, bulkDesc);

            createNotification(
                null,
                'Students Graduated',
                `${count} student(s) status updated to Graduated.`,
                'student'
            );
            emitStudentUpdated({ action: 'bulkGraduate', count });
        }

        res.json({ message: `${count} student(s) successfully graduated.` });
    } catch (error) {
        console.error('bulkGraduate error:', error);
        res.status(500).json({ message: 'Failed to bulk graduate students', error: error.message });
    }
};

// ============================================================
// PUT /api/students/:id — update student record
// ============================================================
exports.updateStudent = (req, res) => {
    const { id } = req.params;
    let { lrn, firstName, middleName, lastName, extension, sex, birthDate, status, academicYearId, gradeLevel, sectionId, trackStrand, is4ps } = req.body;
    birthDate = normalizeBirthDate(birthDate);

    // ---- Existence check ----
    const existing = db.prepare('SELECT * FROM students WHERE id = ?').get(id);
    if (!existing) return res.status(404).json({ message: 'Student not found.' });

    // Teacher restrictions: verify section access and limit editable fields
    const isTeacher = req.user?.role?.toLowerCase() === 'teacher';
    if (isTeacher) {
        const hasAccess = db.prepare(`
            SELECT 1
            FROM enrollments e
            JOIN teacher_sections ts ON e.section_id = ts.section_id
            WHERE e.student_id = ? AND ts.teacher_id = ?
        `).get(id, req.user.id);
        if (!hasAccess) {
            return res.status(403).json({ message: "Access denied to update this student." });
        }
        // Teachers can ONLY edit: Name, Date of Birth, Sex, 4Ps Beneficiary
        // Lock non-editable fields to existing student record values
        status = existing.status;
        lrn = existing.lrn;
        academicYearId = null;
        gradeLevel = null;
        sectionId = null;
    }

    // ---- Server-side validation ----
    const errors = [];
    if (!lrn || !isValidLRN(lrn))           errors.push('LRN must be exactly 12 digits.');
    if (!firstName || !firstName.trim())     errors.push('First name is required.');
    if (!lastName  || !lastName.trim())      errors.push('Last name is required.');
    if (!sex       || !['Male', 'Female'].includes(sex)) errors.push('Sex must be Male or Female.');
    if (birthDate) {
        const dob = new Date(birthDate);
        if (isNaN(dob.getTime()))            errors.push('Invalid date of birth format.');
        else if (dob > new Date())           errors.push('Date of birth cannot be in the future.');
    }
    if (status && !['Enrolled', 'Graduated', 'Transferred', 'Dropped', 'Inactive'].includes(status)) {
        errors.push('Invalid status value.');
    }
    if (status === 'Graduated') {
        const hasGradGrade = db.prepare(`
            SELECT 1 FROM enrollments
            WHERE student_id = ? AND grade_level IN (10, 12)
            LIMIT 1
        `).get(id);
        const effGrade = gradeLevel ? parseInt(gradeLevel) : null;
        if (!hasGradGrade && effGrade !== 10 && effGrade !== 12) {
            errors.push('Graduation status is only applicable for students with Grade 10 or Grade 12 enrollments.');
        }
    }
    if (academicYearId > 0 || sectionId > 0) {
        if (!academicYearId)                     errors.push('Academic year is required.');
        if (!gradeLevel)                         errors.push('Grade level is required.');
        if (!sectionId)                          errors.push('Section is required.');
    }

    if (errors.length) return res.status(400).json({ message: errors[0], errors });

    // ---- Duplicate LRN check (excluding self) ----
    const duplicate = db.prepare('SELECT id FROM students WHERE lrn = ? AND id != ?').get(lrn.trim(), id);
    if (duplicate) return res.status(409).json({ message: `Another student already has LRN ${lrn}.` });

    const fnUpper = firstName.trim().toUpperCase();
    const mnUpper = middleName?.trim() ? middleName.trim().toUpperCase() : null;
    const lnUpper = lastName.trim().toUpperCase();
    const extUpper = extension?.trim() ? extension.trim().toUpperCase() : null;

    // ---- Duplicate Name check (excluding self) ----
    const duplicateName = findDuplicateStudentByName(fnUpper, mnUpper, lnUpper, id);
    if (duplicateName) {
        const fullName = [fnUpper, mnUpper, lnUpper].filter(Boolean).join(' ');
        return res.status(409).json({
            message: `Another student named "${fullName}" already exists (LRN: ${duplicateName.lrn}).`
        });
    }

    try {
        db.transaction(() => {
            db.prepare(`
                UPDATE students
                SET lrn = ?, first_name = ?, middle_name = ?, last_name = ?,
                    extension = ?, sex = ?, birth_date = ?, status = ?, is_4ps = ?
                WHERE id = ?
            `).run(
                lrn.trim(),
                fnUpper,
                mnUpper,
                lnUpper,
                extUpper,
                sex,
                birthDate || null,
                status || 'Enrolled',
                is4ps ? 1 : 0,
                id
            );

            if (academicYearId > 0 && gradeLevel > 0 && sectionId > 0) {
                // Get existing enrollment for the specific academic year
                const existingEnrollment = db.prepare(`
                    SELECT e.* FROM enrollments e
                    WHERE e.student_id = ? AND e.academic_year_id = ?
                    LIMIT 1
                `).get(id, academicYearId);

                const progressionCheck = validateEnrollmentProgression(
                    id,
                    academicYearId,
                    gradeLevel,
                    existingEnrollment ? existingEnrollment.id : null
                );
                if (!progressionCheck.valid) {
                    return res.status(400).json({ message: progressionCheck.message });
                }

                if (existingEnrollment) {
                    // Update grade_level, section, and track_strand if they differ
                    if (existingEnrollment.grade_level !== parseInt(gradeLevel) ||
                        existingEnrollment.section_id !== parseInt(sectionId) ||
                        existingEnrollment.track_strand !== (trackStrand || null)) {
                        db.prepare(`
                            UPDATE enrollments
                            SET grade_level = ?, section_id = ?, track_strand = ?
                            WHERE id = ?
                        `).run(parseInt(gradeLevel), sectionId, trackStrand || null, existingEnrollment.id);
                        logActivity(req.user?.id, 'UPDATE', 'enrollment', existingEnrollment.id, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn.trim()));
                    }
                } else {
                    // No enrollment for this year, create a new one
                    const resEnr = db.prepare(`
                        INSERT INTO enrollments (student_id, academic_year_id, section_id, grade_level, track_strand)
                        VALUES (?, ?, ?, ?, ?)
                    `).run(id, academicYearId, sectionId, gradeLevel, trackStrand || null);
                    logActivity(req.user?.id, 'CREATE', 'enrollment', resEnr.lastInsertRowid, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn.trim()));
                }
            }

            // Auto-archive documents if status is non-enrolled
            const newStatus = status || 'Enrolled';
            if (['Graduated', 'Transferred', 'Dropped', 'Inactive'].includes(newStatus)) {
                db.prepare(`
                    UPDATE documents
                    SET status = 'Archived'
                    WHERE student_id = ? AND deleted_at IS NULL
                `).run(id);
            } else if (newStatus === 'Enrolled') {
                db.prepare(`
                    UPDATE documents
                    SET status = 'Completed'
                    WHERE student_id = ? AND deleted_at IS NULL AND status = 'Archived'
                `).run(id);
            }
        })();

        const formatFullName = (f, m, l, ext) =>
            [f, m, l, ext].map(v => (v || '').trim()).filter(Boolean).join(' ');

        const changes = [];
        const oldLrn = (existing.lrn || '').trim();
        const newLrn = lrn.trim();
        if (oldLrn !== newLrn) {
            changes.push(`LRN: ${oldLrn || 'None'} → ${newLrn}`);
        }

        const oldName = formatFullName(existing.first_name, existing.middle_name, existing.last_name, existing.extension);
        const newName = formatFullName(firstName, middleName, lastName, extension);
        if (oldName !== newName) {
            changes.push(`Name: ${oldName} → ${newName}`);
        }

        const oldSex = (existing.sex || '').trim() || 'Not set';
        const newSex = (sex || '').trim() || 'Not set';
        if (oldSex !== newSex) {
            changes.push(`Sex: ${oldSex} → ${newSex}`);
        }

        const oldStatus = existing.status || 'Enrolled';
        const effectiveNewStatus = status || 'Enrolled';
        if (oldStatus !== effectiveNewStatus) {
            changes.push(`Status: ${oldStatus} → ${effectiveNewStatus}`);
        }

        const oldDob = normalizeBirthDate(existing.birth_date) || 'Not set';
        const newDob = birthDate || 'Not set';
        if (oldDob !== newDob) {
            changes.push(`Date of Birth: ${oldDob} → ${newDob}`);
        }

        const old4ps = existing.is_4ps ? 'Yes' : 'No';
        const new4ps = is4ps ? 'Yes' : 'No';
        if (old4ps !== new4ps) {
            changes.push(`4Ps Beneficiary: ${old4ps} → ${new4ps}`);
        }

        const studentHeader = `${lastName.trim()}, ${firstName.trim()} (LRN: ${newLrn})`;
        const updateLogDesc = changes.length > 0
            ? `Updated student ${studentHeader}:\n${changes.map(c => `• ${c}`).join('\n')}`
            : `Updated student ${studentHeader}`;

        logActivity(req.user?.id, 'UPDATE', 'student', id, updateLogDesc);
        createNotification(null, 'Student Updated', `Student ${firstName} ${lastName} (LRN: ${lrn.trim()}) record was updated.`, 'student', 'student', id);
        emitStudentUpdated({ id, lrn: lrn.trim() });
        res.json({ message: 'Student updated successfully.' });
    } catch (error) {
        console.error('updateStudent error:', error);
        res.status(500).json({ message: 'Failed to update student.', error: error.message });
    }
};

// ============================================================
// DELETE /api/students/:id
// ============================================================
exports.deleteStudent = (req, res) => {
    const { id } = req.params;

    const student = db.prepare('SELECT * FROM students WHERE id = ?').get(id);
    if (!student) return res.status(404).json({ message: 'Student not found.' });

    try {
        db.transaction(() => {
            const folder = db.prepare('SELECT id FROM document_folders WHERE student_id = ?').get(id);
            if (folder) {
                db.prepare('DELETE FROM documents WHERE folder_id = ?').run(folder.id);
                db.prepare('DELETE FROM document_folders WHERE id = ?').run(folder.id);
            }
            db.prepare('DELETE FROM enrollments WHERE student_id = ?').run(id);
            db.prepare('DELETE FROM students WHERE id = ?').run(id);
        })();

        logActivity(req.user?.id, 'DELETE', 'student', id, `Deleted student: ${student.first_name} ${student.last_name} (LRN: ${student.lrn})`);
        createNotification(null, 'Student Deleted', `Student ${student.first_name} ${student.last_name} was removed.`, 'student', 'student', id);
        emitStudentDeleted({ id });
        res.json({ message: 'Student deleted successfully.' });
    } catch (error) {
        console.error('deleteStudent error:', error);
        res.status(500).json({ message: 'Failed to delete student.', error: error.message });
    }
};

// ============================================================
// POST /api/students/verify-lrns
// ============================================================
exports.verifyLrns = (req, res) => {
    const { lrns } = req.body;
    if (!Array.isArray(lrns)) {
        return res.status(400).json({ message: 'lrns must be an array' });
    }

    try {
        const uniqueLrns = [...new Set(lrns.map(l => String(l).trim()).filter(l => l.length > 0))];
        if (uniqueLrns.length === 0) {
            return res.json({ verified: [] });
        }

        const placeholders = uniqueLrns.map(() => '?').join(',');
        const foundStudents = db.prepare(`
            SELECT id, lrn, first_name, last_name, status 
            FROM students 
            WHERE lrn IN (${placeholders})
        `).all(...uniqueLrns);

        const foundMap = new Map(foundStudents.map(s => [s.lrn, s]));

        const verified = uniqueLrns.map(lrn => {
            const st = foundMap.get(lrn);
            if (st) {
                return {
                    lrn,
                    studentId: st.id,
                    firstName: st.first_name,
                    lastName: st.last_name,
                    status: st.status,
                    found: true
                };
            } else {
                return {
                    lrn,
                    found: false
                };
            }
        });

        res.json({ verified });
    } catch (error) {
        console.error('verifyLrns error:', error);
        res.status(500).json({ message: 'Failed to verify LRNs', error: error.message });
    }
};

// ============================================================
// POST /api/students/bulk-enroll
// ============================================================
exports.bulkEnrollStudents = (req, res) => {
    const { studentIds, academicYearId, sectionId, gradeLevel, trackStrand } = req.body;
    if (!Array.isArray(studentIds) || studentIds.length === 0) {
        return res.status(400).json({ message: 'studentIds must be a non-empty array' });
    }
    if (!academicYearId || !sectionId || !gradeLevel) {
        return res.status(400).json({ message: 'academicYearId, sectionId, and gradeLevel are required' });
    }
    try {
        let studentRows = [];
        db.transaction(() => {
            const getExistingEnrollment = db.prepare(`
                SELECT e.* FROM enrollments e
                WHERE e.student_id = ? AND e.academic_year_id = ?
                LIMIT 1
            `);
            const updateEnrollment = db.prepare('UPDATE enrollments SET grade_level = ?, section_id = ?, track_strand = ? WHERE id = ?');
            const insertEnrollment = db.prepare('INSERT INTO enrollments (student_id, academic_year_id, section_id, grade_level, track_strand) VALUES (?, ?, ?, ?, ?)');
            const updateStudentStatus = db.prepare('UPDATE students SET status = ? WHERE id = ?');
            
            const getStudentInfo = db.prepare('SELECT id, first_name, last_name, lrn FROM students WHERE id = ?');
            for (const studentId of studentIds) {
                const st = getStudentInfo.get(studentId);
                if (st) studentRows.push(st);
                const lrn = st?.lrn || studentId;
                const existing = getExistingEnrollment.get(studentId, academicYearId);
                const excludeId = existing ? existing.id : null;

                const progressionCheck = validateEnrollmentProgression(studentId, academicYearId, gradeLevel, excludeId);
                if (!progressionCheck.valid) {
                    const studentLabel = st ? `${[st.first_name, st.last_name].filter(Boolean).join(' ') || 'Student'} (${lrn})` : `Student ID ${studentId}`;
                    throw new Error(`${studentLabel}: ${progressionCheck.message}`);
                }

                if (existing) {
                    if (existing.grade_level !== parseInt(gradeLevel) ||
                        existing.section_id !== parseInt(sectionId) ||
                        existing.track_strand !== (trackStrand || null)) {
                        updateEnrollment.run(parseInt(gradeLevel), sectionId, trackStrand || null, existing.id);
                        logActivity(req.user?.id, 'UPDATE', 'enrollment', existing.id, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn));
                    }
                } else {
                    const resIns = insertEnrollment.run(studentId, academicYearId, sectionId, gradeLevel, trackStrand || null);
                    logActivity(req.user?.id, 'CREATE', 'enrollment', resIns.lastInsertRowid, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn));
                }
                updateStudentStatus.run('Enrolled', studentId);
            }
        })();

        const ay = db.prepare('SELECT year_range FROM academic_years WHERE id = ?').get(academicYearId);
        const sec = db.prepare('SELECT name FROM sections WHERE id = ?').get(sectionId);
        const gradeStr = String(gradeLevel).toLowerCase().startsWith('grade') ? gradeLevel : `Grade ${gradeLevel}`;
        const targetDetails = [ay?.year_range, gradeStr, sec?.name].filter(Boolean).join(' - ');
        const formatStudent = (s) => `${[s.first_name, s.last_name].filter(Boolean).join(' ') || 'Student'} (${s.lrn})`;
        const studentListText = studentRows.map(s => `• ${formatStudent(s)}`).join('\n');
        const bulkDesc = studentRows.length > 1
            ? `Bulk enrolled ${studentRows.length} students${targetDetails ? ` in ${targetDetails}` : ''}:\n${studentListText}`
            : (studentRows.length === 1
                ? `Bulk enrolled 1 student${targetDetails ? ` in ${targetDetails}` : ''}: ${formatStudent(studentRows[0])}`
                : `Bulk enrolled ${studentIds.length} students${targetDetails ? ` in ${targetDetails}` : ''}`);
        logActivity(req.user?.id, 'UPDATE', 'student', null, bulkDesc);
        createNotification(null, 'Students Enrolled', `${studentIds.length} student(s) enrolled into section.`, 'student', 'section', sectionId);
        res.json({ message: `Successfully enrolled ${studentIds.length} students.` });
    } catch (error) {
        console.error('bulkEnrollStudents error:', error);
        res.status(500).json({ message: 'Failed to bulk enroll students', error: error.message });
    }
};

// ============================================================
// POST /api/students/bulk-status
// ============================================================
exports.bulkStatusStudents = (req, res) => {
    const { studentIds, status } = req.body;
    if (!Array.isArray(studentIds) || studentIds.length === 0) {
        return res.status(400).json({ message: 'studentIds must be a non-empty array' });
    }
    if (!status || !['Enrolled', 'Graduated', 'Transferred', 'Dropped', 'Inactive'].includes(status)) {
        return res.status(400).json({ message: 'Invalid status value' });
    }
    if (status === 'Graduated') {
        const eligibleStudents = db.prepare(`
            SELECT DISTINCT s.id
            FROM students s
            JOIN enrollments e ON s.id = e.student_id
            WHERE s.id IN (${studentIds.map(() => '?').join(',')})
              AND e.grade_level IN (10, 12)
        `).all(...studentIds);
        const eligibleIds = eligibleStudents.map(s => s.id);
        if (eligibleIds.length === 0) {
            return res.status(400).json({ message: 'None of the selected students are enrolled in Grade 10 or Grade 12 to be marked as Graduated.' });
        }
    }
    try {
        let studentRows = [];
        db.transaction(() => {
            const stmt = db.prepare('UPDATE students SET status = ? WHERE id = ?');
            const archiveDocs = db.prepare('UPDATE documents SET status = \'Archived\' WHERE student_id = ? AND deleted_at IS NULL');
            const getStudentInfo = db.prepare('SELECT id, first_name, last_name, lrn FROM students WHERE id = ?');
            for (const id of studentIds) {
                const st = getStudentInfo.get(id);
                if (st) studentRows.push(st);
                stmt.run(status, id);
                if (['Graduated', 'Transferred', 'Dropped', 'Inactive'].includes(status)) {
                    archiveDocs.run(id);
                }
            }
        })();

        const formatStudent = (s) => `${[s.first_name, s.last_name].filter(Boolean).join(' ') || 'Student'} (${s.lrn})`;
        const studentListText = studentRows.map(s => `• ${formatStudent(s)}`).join('\n');
        const bulkDesc = studentRows.length > 1
            ? `Bulk updated status to "${status}" for ${studentRows.length} students:\n${studentListText}`
            : (studentRows.length === 1
                ? `Updated status to "${status}" for 1 student: ${formatStudent(studentRows[0])}`
                : `Bulk updated status to "${status}" for ${studentIds.length} students`);
        logActivity(req.user?.id, 'UPDATE', 'student', null, bulkDesc);
        emitStudentUpdated({ action: 'bulkStatus', studentIds, status });
        res.json({ message: `Successfully updated status to "${status}" for ${studentIds.length} students.` });
    } catch (error) {
        console.error('bulkStatusStudents error:', error);
        res.status(500).json({ message: 'Failed to bulk update status', error: error.message });
    }
};

// ============================================================
// POST /api/students/:id/enrollments
// ============================================================
exports.addEnrollment = (req, res) => {
    const { id: studentId } = req.params;
    const { academicYearId, sectionId, gradeLevel, trackStrand } = req.body;

    if (!academicYearId || !sectionId || !gradeLevel) {
        return res.status(400).json({ message: 'academicYearId, sectionId, and gradeLevel are required' });
    }

    const student = db.prepare('SELECT id FROM students WHERE id = ?').get(studentId);
    if (!student) return res.status(404).json({ message: 'Student not found.' });

    if (req.user && req.user.role === 'teacher') {
        const isAssigned = db.prepare(`
            SELECT 1 FROM teacher_sections
            WHERE teacher_id = ? AND section_id = ?
        `).get(req.user.id, sectionId);
        if (!isAssigned) {
            return res.status(403).json({ message: "You can only enroll students into sections assigned to you." });
        }
    }

    const progressionCheck = validateEnrollmentProgression(studentId, academicYearId, gradeLevel);
    if (!progressionCheck.valid) {
        return res.status(400).json({ message: progressionCheck.message });
    }

    try {
        const info = db.prepare(`
            INSERT INTO enrollments (student_id, academic_year_id, section_id, grade_level, track_strand)
            VALUES (?, ?, ?, ?, ?)
        `).run(studentId, academicYearId, sectionId, gradeLevel, trackStrand || null);

        const studentRow = db.prepare('SELECT lrn FROM students WHERE id = ?').get(studentId);
        const lrn = studentRow?.lrn || studentId;
        logActivity(req.user?.id, 'CREATE', 'enrollment', info.lastInsertRowid, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn));
        createNotification(null, 'Student Enrolled', `Student (LRN: ${lrn}) was enrolled in a new section.`, 'student', 'student', studentId);
        emitStudentUpdated({ id: studentId });
        res.status(201).json({ message: 'Enrollment added successfully', id: info.lastInsertRowid });
    } catch (error) {
        console.error('addEnrollment error:', error);
        res.status(500).json({ message: 'Failed to add enrollment', error: error.message });
    }
};

// ============================================================
// POST /api/students/:id/verify-enrollments
// ============================================================
exports.verifyStudentEnrollments = (req, res) => {
    const { id: studentId } = req.params;
    const { enrollments } = req.body;

    if (!Array.isArray(enrollments) || enrollments.length === 0) {
        return res.status(400).json({ message: 'enrollments must be a non-empty array' });
    }

    const student = db.prepare('SELECT id, lrn, first_name, last_name FROM students WHERE id = ?').get(studentId);
    if (!student) return res.status(404).json({ message: 'Student not found.' });

    const allAcademicYears = db.prepare('SELECT id, year_range, status FROM academic_years ORDER BY year_range ASC').all();
    const allSections = db.prepare('SELECT id, name, grade_level, academic_year_id FROM sections').all();

    // Query existing enrollments for this student
    const existingEnrollments = db.prepare(`
        SELECT e.id, e.grade_level, e.academic_year_id, ay.year_range, sec.name as section_name
        FROM enrollments e
        JOIN academic_years ay ON e.academic_year_id = ay.id
        LEFT JOIN sections sec ON e.section_id = sec.id
        WHERE e.student_id = ?
        ORDER BY ay.year_range ASC
    `).all(studentId);

    const verifiedRecords = [];
    const seenYearsInBatch = new Set();

    const cleanStr = (s) => (s != null ? String(s).trim() : '');
    const normalizeYear = (s) => cleanStr(s).replace(/\s+/g, '');

    for (let i = 0; i < enrollments.length; i++) {
        const item = enrollments[i];
        const rawSchoolYear = cleanStr(item.schoolYear || item.yearRange);
        const rawGradeLevel = cleanStr(item.gradeLevel);
        const rawSection = cleanStr(item.section || item.sectionName);
        const rawTrack = cleanStr(item.trackStrand || item.track);

        const rec = {
            index: i,
            schoolYear: rawSchoolYear,
            gradeLevel: rawGradeLevel,
            sectionName: rawSection,
            trackStrand: rawTrack || null,
            academicYearId: null,
            sectionId: null,
            parsedGradeLevel: null,
            isValid: false,
            error: null,
        };

        if (!rawSchoolYear || !rawGradeLevel || !rawSection) {
            rec.error = 'School Year, Grade Level, and Section are all required.';
            verifiedRecords.push(rec);
            continue;
        }

        // Match School Year
        const normTargetYear = normalizeYear(rawSchoolYear);
        const matchedAy = allAcademicYears.find(ay => normalizeYear(ay.year_range) === normTargetYear);
        if (!matchedAy) {
            const available = allAcademicYears.map(a => a.year_range).slice(-5).join(', ');
            rec.error = `School Year "${rawSchoolYear}" does not exist in the system.${available ? ` (Available: ${available})` : ''}`;
            verifiedRecords.push(rec);
            continue;
        }
        rec.academicYearId = matchedAy.id;
        rec.schoolYear = matchedAy.year_range;

        // Match Grade Level (7 - 12)
        const gradeDigits = rawGradeLevel.match(/\d+/);
        const gLevel = gradeDigits ? parseInt(gradeDigits[0], 10) : NaN;
        if (isNaN(gLevel) || gLevel < 7 || gLevel > 12) {
            rec.error = `Invalid Grade Level "${rawGradeLevel}". Must be between 7 and 12.`;
            verifiedRecords.push(rec);
            continue;
        }
        rec.parsedGradeLevel = gLevel;

        // Match Section for that Academic Year and Grade Level
        const sectionMatch = allSections.find(s => 
            s.academic_year_id === matchedAy.id &&
            s.grade_level === gLevel &&
            s.name.toLowerCase() === rawSection.toLowerCase()
        );

        if (!sectionMatch) {
            const availableForGrade = allSections
                .filter(s => s.academic_year_id === matchedAy.id && s.grade_level === gLevel)
                .map(s => s.name);

            if (availableForGrade.length > 0) {
                rec.error = `Section "${rawSection}" not found for Grade ${gLevel} in S.Y. ${matchedAy.year_range}. Available sections: ${availableForGrade.join(', ')}.`;
            } else {
                rec.error = `No sections configured for Grade ${gLevel} in S.Y. ${matchedAy.year_range}.`;
            }
            verifiedRecords.push(rec);
            continue;
        }
        rec.sectionId = sectionMatch.id;
        rec.sectionName = sectionMatch.name;

        // Check if duplicate year in this CSV batch
        if (seenYearsInBatch.has(matchedAy.id)) {
            rec.error = `Duplicate School Year: "${matchedAy.year_range}" is specified more than once in this batch.`;
            verifiedRecords.push(rec);
            continue;
        }
        seenYearsInBatch.add(matchedAy.id);

        // Check if student is already enrolled in this school year in DB
        const existingInYear = existingEnrollments.find(e => e.academic_year_id === matchedAy.id || normalizeYear(e.year_range) === normTargetYear);
        if (existingInYear) {
            rec.error = `Already enrolled: Student is already enrolled in Grade ${existingInYear.grade_level}${existingInYear.section_name ? ` - ${existingInYear.section_name}` : ''} for S.Y. ${existingInYear.year_range}.`;
            verifiedRecords.push(rec);
            continue;
        }

        // Progression validation against existing enrollments
        let progressionError = null;
        const targetStartYear = parseStartYear(matchedAy.year_range);
        for (const other of existingEnrollments) {
            const otherStartYear = parseStartYear(other.year_range);
            if (other.year_range < matchedAy.year_range) {
                if (gLevel < other.grade_level) {
                    progressionError = `Progression error: Cannot enroll in Grade ${gLevel} for S.Y. ${matchedAy.year_range}. Student was already enrolled in Grade ${other.grade_level} in earlier S.Y. ${other.year_range} (downgrading restriction).`;
                    break;
                }
                if (targetStartYear !== null && otherStartYear !== null) {
                    const yearDiff = targetStartYear - otherStartYear;
                    if (yearDiff > 0 && (gLevel - other.grade_level) > yearDiff) {
                        progressionError = `Progression error: Cannot enroll in Grade ${gLevel} for S.Y. ${matchedAy.year_range}. Student was enrolled in Grade ${other.grade_level} in earlier S.Y. ${other.year_range}. Cannot jump ${gLevel - other.grade_level} grade levels in ${yearDiff} academic year(s) (maximum allowed grade is Grade ${other.grade_level + yearDiff}).`;
                        break;
                    }
                }
            } else if (other.year_range > matchedAy.year_range) {
                if (gLevel > other.grade_level) {
                    progressionError = `Progression error: Cannot enroll in Grade ${gLevel} for S.Y. ${matchedAy.year_range}. Student is already enrolled in Grade ${other.grade_level} in subsequent S.Y. ${other.year_range} (downgrading restriction).`;
                    break;
                }
                if (targetStartYear !== null && otherStartYear !== null) {
                    const yearDiff = otherStartYear - targetStartYear;
                    if (yearDiff > 0 && (other.grade_level - gLevel) > yearDiff) {
                        progressionError = `Progression error: Cannot enroll in Grade ${gLevel} for S.Y. ${matchedAy.year_range}. Student is enrolled in Grade ${other.grade_level} in subsequent S.Y. ${other.year_range}. Cannot jump ${other.grade_level - gLevel} grade levels in ${yearDiff} academic year(s) (minimum allowed grade for S.Y. ${matchedAy.year_range} is Grade ${other.grade_level - yearDiff}).`;
                        break;
                    }
                }
            }
        }
        if (progressionError) {
            rec.error = progressionError;
            verifiedRecords.push(rec);
            continue;
        }

        rec.isValid = true;
        verifiedRecords.push(rec);
    }

    // Validate progression AMONG valid batch items
    const validBatchItems = verifiedRecords.filter(r => r.isValid);
    validBatchItems.sort((a, b) => a.schoolYear.localeCompare(b.schoolYear));

    for (let i = 0; i < validBatchItems.length; i++) {
        for (let j = i + 1; j < validBatchItems.length; j++) {
            const current = validBatchItems[i];
            const next = validBatchItems[j];
            if (!next.isValid) continue;

            if (current.schoolYear < next.schoolYear) {
                if (current.parsedGradeLevel > next.parsedGradeLevel) {
                    next.isValid = false;
                    next.error = `Progression error: Grade ${next.parsedGradeLevel} in S.Y. ${next.schoolYear} cannot downgrade from Grade ${current.parsedGradeLevel} in earlier S.Y. ${current.schoolYear}.`;
                } else {
                    const currStartYear = parseStartYear(current.schoolYear);
                    const nextStartYear = parseStartYear(next.schoolYear);
                    if (currStartYear !== null && nextStartYear !== null && nextStartYear > currStartYear) {
                        const yearDiff = nextStartYear - currStartYear;
                        const maxGrade = current.parsedGradeLevel + yearDiff;
                        if (next.parsedGradeLevel > maxGrade) {
                            next.isValid = false;
                            next.error = `Progression error: Grade ${next.parsedGradeLevel} in S.Y. ${next.schoolYear} cannot jump from Grade ${current.parsedGradeLevel} in earlier S.Y. ${current.schoolYear} (maximum allowed grade is Grade ${maxGrade}).`;
                        }
                    }
                }
            }
        }
    }

    const allValid = verifiedRecords.length > 0 && verifiedRecords.every(r => r.isValid);
    const validCount = verifiedRecords.filter(r => r.isValid).length;

    return res.json({
        success: true,
        allValid,
        validCount,
        totalCount: verifiedRecords.length,
        results: verifiedRecords,
    });
};

// ============================================================
// POST /api/students/:id/bulk-enrollments
// ============================================================
exports.bulkAddStudentEnrollments = (req, res) => {
    const { id: studentId } = req.params;
    const { enrollments } = req.body;

    if (!Array.isArray(enrollments) || enrollments.length === 0) {
        return res.status(400).json({ message: 'enrollments must be a non-empty array' });
    }

    const student = db.prepare('SELECT id, lrn, first_name, last_name FROM students WHERE id = ?').get(studentId);
    if (!student) return res.status(404).json({ message: 'Student not found.' });

    try {
        let insertedCount = 0;

        db.transaction(() => {
            const insertEnrollment = db.prepare(`
                INSERT INTO enrollments (student_id, academic_year_id, section_id, grade_level, track_strand)
                VALUES (?, ?, ?, ?, ?)
            `);
            const updateStudentStatus = db.prepare('UPDATE students SET status = ? WHERE id = ?');

            // Sort batch chronologically before validation and insertion
            const allAYs = db.prepare('SELECT id, year_range FROM academic_years').all();
            const yearMap = new Map(allAYs.map(ay => [ay.id, ay.year_range]));
            const sortedBatch = [...enrollments].sort((a, b) => {
                const yrA = yearMap.get(a.academicYearId) || '';
                const yrB = yearMap.get(b.academicYearId) || '';
                const cmp = yrA.localeCompare(yrB);
                if (cmp !== 0) return cmp;
                return (a.gradeLevel || 0) - (b.gradeLevel || 0);
            });

            for (const item of sortedBatch) {
                const { academicYearId, sectionId, gradeLevel, trackStrand } = item;
                if (!academicYearId || !sectionId || !gradeLevel) {
                    throw new Error('Each enrollment requires academicYearId, sectionId, and gradeLevel');
                }

                // Verify progression before inserting
                const progressionCheck = validateEnrollmentProgression(studentId, academicYearId, gradeLevel);
                if (!progressionCheck.valid) {
                    throw new Error(progressionCheck.message);
                }

                const resIns = insertEnrollment.run(studentId, academicYearId, sectionId, gradeLevel, trackStrand || null);
                insertedCount++;

                const logDesc = getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, student.lrn, `${student.first_name} ${student.last_name}`);
                logActivity(req.user?.id, 'CREATE', 'enrollment', resIns.lastInsertRowid, logDesc);
            }

            // Ensure student status is updated to Enrolled
            updateStudentStatus.run('Enrolled', studentId);
        })();

        // Overall activity log and notification
        logActivity(
            req.user?.id,
            'CREATE',
            'enrollment',
            studentId,
            `Imported ${insertedCount} enrollment record(s) via CSV for student ${student.first_name} ${student.last_name} (${student.lrn})`
        );
        createNotification(
            null,
            'Enrollments Imported',
            `${insertedCount} enrollment(s) imported for ${student.first_name} ${student.last_name}.`,
            'student',
            'student',
            studentId
        );
        emitStudentUpdated({ id: studentId });

        res.status(201).json({
            success: true,
            message: `Successfully imported ${insertedCount} enrollment(s) for ${student.first_name} ${student.last_name}.`,
            count: insertedCount,
        });
    } catch (error) {
        console.error('bulkAddStudentEnrollments error:', error);
        res.status(400).json({ message: error.message || 'Failed to bulk import enrollments.' });
    }
};

// ============================================================
// PUT /api/students/enrollments/:enrollmentId
// ============================================================
exports.updateEnrollment = (req, res) => {
    const { enrollmentId } = req.params;
    const { academicYearId, sectionId, gradeLevel, trackStrand } = req.body;

    if (!academicYearId || !sectionId || !gradeLevel) {
        return res.status(400).json({ message: 'academicYearId, sectionId, and gradeLevel are required' });
    }

    const existing = db.prepare('SELECT * FROM enrollments WHERE id = ?').get(enrollmentId);
    if (!existing) return res.status(404).json({ message: 'Enrollment not found.' });

    const progressionCheck = validateEnrollmentProgression(existing.student_id, academicYearId, gradeLevel, enrollmentId);
    if (!progressionCheck.valid) {
        return res.status(400).json({ message: progressionCheck.message });
    }

    try {
        db.prepare(`
            UPDATE enrollments
            SET academic_year_id = ?, section_id = ?, grade_level = ?, track_strand = ?
            WHERE id = ?
        `).run(academicYearId, sectionId, gradeLevel, trackStrand || null, enrollmentId);

        const studentRow = db.prepare('SELECT lrn FROM students WHERE id = ?').get(existing.student_id);
        const lrn = studentRow?.lrn || existing.student_id;
        logActivity(req.user?.id, 'UPDATE', 'enrollment', enrollmentId, getEnrollmentLogDesc(academicYearId, gradeLevel, sectionId, lrn));
        emitStudentUpdated({ id: existing.student_id });
        res.json({ message: 'Enrollment updated successfully' });
    } catch (error) {
        console.error('updateEnrollment error:', error);
        res.status(500).json({ message: 'Failed to update enrollment', error: error.message });
    }
};

// ============================================================
// DELETE /api/students/enrollments/:enrollmentId
// ============================================================
exports.deleteEnrollment = (req, res) => {
    const { enrollmentId } = req.params;

    const existing = db.prepare('SELECT * FROM enrollments WHERE id = ?').get(enrollmentId);
    if (!existing) return res.status(404).json({ message: 'Enrollment not found.' });

    try {
        db.prepare('DELETE FROM enrollments WHERE id = ?').run(enrollmentId);
        const studentRow = db.prepare('SELECT lrn FROM students WHERE id = ?').get(existing.student_id);
        const lrn = studentRow?.lrn || existing.student_id;
        logActivity(req.user?.id, 'DELETE', 'enrollment', enrollmentId, getEnrollmentLogDesc(existing.academic_year_id, existing.grade_level, existing.section_id, lrn));
        emitStudentUpdated({ id: existing.student_id });
        res.json({ message: 'Enrollment deleted successfully' });
    } catch (error) {
        console.error('deleteEnrollment error:', error);
        res.status(500).json({ message: 'Failed to delete enrollment', error: error.message });
    }
};

// ============================================================
// POST /api/students/bulk-ocr-import — bulk create students from OCR
// Each item: { lrn, firstName, middleName?, lastName, extension?, sex,
//              birthDate?, academicYearId, gradeLevel, sectionId,
//              trackStrand?, is4ps? }
// Returns 207: { created, skipped, failed, results[] }
// ============================================================
exports.bulkCreateStudents = (req, res) => {
    const { students } = req.body;

    if (!Array.isArray(students) || students.length === 0) {
        return res.status(400).json({ message: 'No student records provided.' });
    }

    const results = [];
    let created = 0;
    let skipped = 0;
    let failed  = 0;

    const insertOne = db.transaction((s) => {
        // Validate required fields
        const rowErrors = [];
        const lrn = (s.lrn || '').trim();
        const normDob = normalizeBirthDate(s.birthDate);
        if (!isValidLRN(lrn))                                        rowErrors.push('LRN must be exactly 12 digits.');
        if (!s.firstName || !s.firstName.trim())                     rowErrors.push('First name is required.');
        if (!s.lastName  || !s.lastName.trim())                      rowErrors.push('Last name is required.');
        if (!s.sex       || !['Male','Female'].includes(s.sex))      rowErrors.push('Sex must be Male or Female.');
        if (!s.academicYearId)                                       rowErrors.push('Academic year is required.');
        if (!s.gradeLevel)                                           rowErrors.push('Grade level is required.');
        if (!s.sectionId)                                            rowErrors.push('Section is required.');
        if (normDob) {
            const dob = new Date(normDob);
            if (isNaN(dob.getTime()))                                rowErrors.push('Invalid date of birth format.');
            else if (dob > new Date())                               rowErrors.push('Date of birth cannot be in the future.');
        }
        if (rowErrors.length) return { status: 'failed', reason: rowErrors[0] };

        // Duplicate LRN check — skip, don't fail the whole batch
        const existing = db.prepare('SELECT id FROM students WHERE lrn = ?').get(lrn);
        if (existing) return { status: 'skipped', reason: `LRN ${lrn} already exists.` };

        // Duplicate Name check (anti duplication from first, middle, and last name)
        const existingByName = findDuplicateStudentByName(s.firstName, s.middleName, s.lastName);
        if (existingByName) {
            const fullName = [s.firstName, s.middleName, s.lastName].filter(Boolean).map(str => str.trim()).join(' ');
            return {
                status: 'skipped',
                reason: `Student name "${fullName}" already exists (LRN: ${existingByName.lrn}).`
            };
        }

        const fnUpper = s.firstName.trim().toUpperCase();
        const mnUpper = s.middleName?.trim() ? s.middleName.trim().toUpperCase() : null;
        const lnUpper = s.lastName.trim().toUpperCase();
        const extUpper = s.extension?.trim() ? s.extension.trim().toUpperCase() : null;

        // Insert student
        const result = db.prepare(`
            INSERT INTO students (lrn, first_name, middle_name, last_name, extension, sex, birth_date, is_4ps)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        `).run(
            lrn,
            fnUpper,
            mnUpper,
            lnUpper,
            extUpper,
            s.sex,
            normDob || null,
            s.is4ps ? 1 : 0
        );
        const newId = result.lastInsertRowid;

        // Insert enrollment
        const enrRes = db.prepare(`
            INSERT INTO enrollments (student_id, academic_year_id, section_id, grade_level, track_strand)
            VALUES (?, ?, ?, ?, ?)
        `).run(newId, s.academicYearId, s.sectionId, s.gradeLevel, s.trackStrand || null);
        logActivity(req.user?.id, 'CREATE', 'enrollment', enrRes.lastInsertRowid, getEnrollmentLogDesc(s.academicYearId, s.gradeLevel, s.sectionId, lrn));

        // Auto-create student directory
        const folderName = `${sanitizeFolderName(s.lastName)}_${sanitizeFolderName(s.firstName)}_${lrn}`;
        const studentDir = path.join(STUDENT_DIR_ROOT, folderName);
        if (!fs.existsSync(studentDir)) {
            fs.mkdirSync(studentDir, { recursive: true });
        }

        // Auto-create folder record
        try {
            db.prepare(`
                INSERT INTO document_folders (name, student_id, category, created_by)
                VALUES (?, ?, 'root', ?)
            `).run(folderName, newId, req.user?.id || null);
        } catch (_) { /* non-fatal */ }

        logActivity(req.user?.id, 'CREATE', 'student', newId,
            `Created student: ${fnUpper} ${lnUpper} (LRN: ${lrn}) via Bulk OCR Import`);

        createNotification(
            null,
            'New Student Enrolled',
            `Student ${fnUpper} ${lnUpper} (LRN: ${lrn}) was enrolled via Bulk Import.`,
            'student',
            'student',
            newId
        );

        return { status: 'created', id: newId, fullName: `${fnUpper} ${lnUpper}`, lrn };
    });

    const createdStudents = [];
    for (const s of students) {
        try {
            const outcome = insertOne(s);
            results.push({ lrn: (s.lrn || '').trim(), name: `${s.lastName}, ${s.firstName}`, ...outcome });
            if (outcome.status === 'created') {
                created++;
                createdStudents.push({ name: outcome.fullName, lrn: outcome.lrn });
            }
            else if (outcome.status === 'skipped') skipped++;
            else failed++;
        } catch (err) {
            console.error('bulkCreateStudents row error:', err.message);
            results.push({ lrn: (s.lrn || '').trim(), name: `${s.lastName}, ${s.firstName}`, status: 'failed', reason: err.message });
            failed++;
        }
    }

    if (created > 0) {
        if (createdStudents.length > 1) {
            const createdList = createdStudents.map(cs => `• ${cs.name} (${cs.lrn})`).join('\n');
            logActivity(req.user?.id, 'CREATE', 'student', null,
                `Bulk OCR imported ${createdStudents.length} students:\n${createdList}`);
        }
        createNotification(
            null,
            'Bulk OCR Import Complete',
            `${created} student(s) imported via OCR Bulk Import.`,
            'student'
        );
        emitStudentAdded({ action: 'bulkCreate', count: created });
    }

    res.status(207).json({ created, skipped, failed, results });
};

// ============================================================
// GET /api/students/:id/activities — fetch audit/activity trail for a specific student
// ============================================================
exports.getStudentActivities = (req, res) => {
    try {
        const studentId = parseInt(req.params.id);
        if (isNaN(studentId)) {
            return res.status(400).json({ message: 'Invalid student ID.' });
        }

        const student = db.prepare('SELECT id, lrn, first_name, last_name FROM students WHERE id = ?').get(studentId);
        if (!student) {
            return res.status(404).json({ message: 'Student not found.' });
        }

        const searchName = `${student.first_name} ${student.last_name}`.trim();
        const lrn = (student.lrn || '').trim();

        const rows = db.prepare(`
            SELECT
                a.id, a.action, a.entity_type, a.entity_id, a.description, a.created_at,
                COALESCE(u.username, dh.username, 'System') AS username,
                COALESCE(u.first_name || ' ' || u.last_name, dh.full_name, 'System') AS performed_by
            FROM activity_log a
            LEFT JOIN users u ON a.user_id = u.id
            LEFT JOIN deleted_users_history dh ON a.user_id = dh.deleted_user_id
            WHERE (a.entity_type = 'student' AND a.entity_id = ?)
               OR (a.entity_type = 'document' AND a.entity_id IN (SELECT id FROM documents WHERE student_id = ?))
               OR (a.entity_type = 'enrollment' AND a.entity_id IN (SELECT id FROM enrollments WHERE student_id = ?))
               OR (a.description LIKE ? OR a.description LIKE ?)
            ORDER BY a.created_at DESC
            LIMIT 50
        `).all(studentId, studentId, studentId, `%${lrn}%`, `%${searchName}%`);

        res.json({ activities: rows });
    } catch (error) {
        console.error('getStudentActivities error:', error);
        res.status(500).json({ message: 'Failed to fetch student activities.', error: error.message });
    }
};

