const db = require('../config/db');
const bcrypt = require('bcrypt');
const fs = require('fs');

const initSchema = () => {
    // ── Migration: Document status rename ──────────────────────────────────
    // Old values: 'Pending', 'Verified', 'Draft', 'Archived'
    // Current values: 'Completed', 'Archived'  (Submitted has been removed)
    // SQLite datetime defaults use (DATETIME('now', 'localtime')) which adheres to process.env.TZ = 'Asia/Manila'
    const docTableInfo = db.prepare("SELECT sql FROM sqlite_master WHERE type='table' AND name='documents'").get();
    if (docTableInfo && docTableInfo.sql.includes("'Pending'")) {
        console.log('Migrating documents table: renaming status values...');
        db.pragma('foreign_keys = OFF');
        db.transaction(() => {
            // Rebuild table with new CHECK constraint by renaming first
            db.prepare("ALTER TABLE documents RENAME TO _documents_old").run();
            db.prepare(`
                CREATE TABLE documents (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    student_id INTEGER NOT NULL,
                    requirement_id INTEGER,
                    file_name TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    document_type TEXT,
                    status TEXT CHECK(status IN ('Completed','Archived')) DEFAULT 'Completed',
                    retention_date DATE,
                    uploaded_by INTEGER,
                    created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                    FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE CASCADE,
                    FOREIGN KEY (requirement_id) REFERENCES document_requirements(id),
                    FOREIGN KEY (uploaded_by) REFERENCES users(id)
                )
            `).run();

            // Copy data and map old status values to new status values during copying
            db.prepare(`
                INSERT INTO documents (id, student_id, requirement_id, file_name, file_path, document_type, status, retention_date, uploaded_by, created_at)
                SELECT id, student_id, requirement_id, file_name, file_path, document_type,
                    CASE 
                        WHEN status IN ('Pending', 'Draft', 'Submitted') THEN 'Completed'
                        WHEN status = 'Verified' THEN 'Completed'
                        ELSE 'Archived'
                    END,
                    retention_date, uploaded_by, created_at
                FROM _documents_old
            `).run();
            db.prepare("DROP TABLE _documents_old").run();
        })();
        db.pragma('foreign_keys = ON');
        console.log('Document status migration completed.');
    }

    // ── Migration: Convert any remaining 'Submitted' rows to 'Completed' ────
    // Handles databases that went through the previous Submitted-era migration
    try {
        db.prepare("UPDATE documents SET status = 'Completed' WHERE status = 'Submitted'").run();
    } catch (_) { /* table may not exist yet on first run */ }

    // ── Migration: Add created_at and updated_at to document_requirements ──
    const reqTableInfo = db.prepare("PRAGMA table_info(document_requirements)").all();
    if (reqTableInfo.length > 0) {
        const hasCreatedAt = reqTableInfo.some(c => c.name === 'created_at');
        const hasUpdatedAt = reqTableInfo.some(c => c.name === 'updated_at');
        
        if (!hasCreatedAt || !hasUpdatedAt) {
            console.log('Migrating document_requirements table: adding created_at/updated_at columns via rebuild...');
            
            db.pragma('foreign_keys = OFF');
            db.transaction(() => {
                // Rename old table
                db.prepare("ALTER TABLE document_requirements RENAME TO _reqs_old").run();

                // Create new table with the correct schema
                db.prepare(`
                    CREATE TABLE document_requirements (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        name TEXT NOT NULL,
                        description TEXT,
                        category TEXT CHECK(category IN ('JHS', 'SHS')) NOT NULL,
                        is_mandatory INTEGER DEFAULT 1,
                        is_enabled INTEGER DEFAULT 1,
                        due_date DATE,
                        accepted_file_types TEXT DEFAULT 'pdf,jpg,jpeg,png',
                        school_levels TEXT DEFAULT 'JHS,SHS',
                        created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                        updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
                    )
                `).run();

                // Copy existing data. If the columns don't exist in the old table, the new table's DEFAULT values won't be used by INSERT SELECT if we just list the old columns. 
                // Wait, if we only SELECT the old columns, the new columns will be filled with their DEFAULT values automatically.
                db.prepare(`
                    INSERT INTO document_requirements (id, name, description, category, is_mandatory, is_enabled, due_date, accepted_file_types, school_levels)
                    SELECT id, name, description, category, is_mandatory, is_enabled, due_date, accepted_file_types, school_levels
                    FROM _reqs_old
                `).run();

                // Drop old table
                db.prepare("DROP TABLE _reqs_old").run();
            })();
            db.pragma('foreign_keys = ON');
            console.log('document_requirements migration completed successfully.');
        }
    }

    // Enable WAL mode for better performance
    db.pragma('journal_mode = WAL');

    // Migration: Collapsing user roles from 3 to 2 (admin and teacher only)
    const tableInfo = db.prepare("SELECT sql FROM sqlite_master WHERE type='table' AND name='users'").get();
    if (tableInfo && tableInfo.sql.includes('super_admin')) {
        console.log('Migrating users table: removing super_admin role check constraint...');
        
        // Temporarily disable foreign keys for the migration rebuild
        db.pragma('foreign_keys = OFF');
        
        db.transaction(() => {
            // Update any super_admin users to admin
            db.prepare("UPDATE users SET role = 'admin' WHERE role = 'super_admin'").run();
            
            // Map default username superadmin to admin if admin is not already present
            const existingAdmin = db.prepare("SELECT id FROM users WHERE username = 'admin'").get();
            if (!existingAdmin) {
                db.prepare("UPDATE users SET username = 'admin' WHERE username = 'superadmin'").run();
            }

            // Rename old table
            db.prepare("ALTER TABLE users RENAME TO _users_old").run();

            // Create new table
            db.prepare(`
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    username TEXT UNIQUE NOT NULL,
                    password TEXT NOT NULL,
                    first_name TEXT NOT NULL,
                    middle_name TEXT,
                    last_name TEXT NOT NULL,
                    extension TEXT,
                    role TEXT CHECK(role IN ('admin', 'teacher')) NOT NULL,
                    email TEXT,
                    phone TEXT,
                    created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                    updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
                )
            `).run();

            // Copy data
            db.prepare(`
                INSERT INTO users (id, username, password, first_name, middle_name, last_name, extension, role, email, phone, created_at, updated_at)
                SELECT id, username, password, first_name, middle_name, last_name, extension, role, email, phone, created_at, updated_at
                FROM _users_old
            `).run();

            // Drop old table
            db.prepare("DROP TABLE _users_old").run();
        })();

        // Re-enable foreign keys
        db.pragma('foreign_keys = ON');
        console.log('Database users table role migration completed successfully.');
    }

    // Migration: Fix foreign keys pointing to _users_old or _documents_old in other tables
    const brokenTables = db.prepare("SELECT name FROM sqlite_master WHERE type='table' AND (sql LIKE '%_users_old%' OR sql LIKE '%_documents_old%')").all();
    if (brokenTables.length > 0) {
        console.log('Migrating tables: rebuilding tables with broken foreign keys pointing to _users_old or _documents_old...', brokenTables.map(t => t.name));
        
        // Temporarily disable foreign keys for rebuild
        db.pragma('foreign_keys = OFF');
        
        db.transaction(() => {
            for (const table of brokenTables) {
                const tableName = table.name;
                console.log(`Rebuilding table: ${tableName}`);
                
                // 1. Rename to temp
                db.prepare(`ALTER TABLE "${tableName}" RENAME TO "_temp_${tableName}"`).run();
                
                // 2. Create the table with correct definition (referencing users)
                if (tableName === 'documents') {
                    db.prepare(`
                        CREATE TABLE documents (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            student_id INTEGER NOT NULL,
                            requirement_id INTEGER,
                            file_name TEXT NOT NULL,
                            file_path TEXT NOT NULL,
                            document_type TEXT,
                            status TEXT CHECK(status IN ('Pending', 'Verified', 'Draft', 'Archived')) DEFAULT 'Pending',
                            retention_date DATE,
                            uploaded_by INTEGER,
                            created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                            FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE CASCADE,
                            FOREIGN KEY (requirement_id) REFERENCES document_requirements(id),
                            FOREIGN KEY (uploaded_by) REFERENCES users(id)
                        )
                    `).run();
                    db.prepare(`
                        INSERT INTO documents (id, student_id, requirement_id, file_name, file_path, document_type, status, retention_date, uploaded_by, created_at)
                        SELECT id, student_id, requirement_id, file_name, file_path, document_type, status, retention_date, uploaded_by, created_at FROM "_temp_${tableName}"
                    `).run();
                } else if (tableName === 'print_queue') {
                    db.prepare(`
                        CREATE TABLE print_queue (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            document_id INTEGER NOT NULL,
                            user_id INTEGER NOT NULL,
                            added_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                            FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE,
                            FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
                        )
                    `).run();
                    db.prepare(`
                        INSERT INTO print_queue (id, document_id, user_id, added_at)
                        SELECT id, document_id, user_id, added_at FROM "_temp_${tableName}"
                    `).run();
                } else if (tableName === 'notifications') {
                    db.prepare(`
                        CREATE TABLE notifications (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            user_id INTEGER,
                            title TEXT NOT NULL,
                            message TEXT NOT NULL,
                            is_read INTEGER DEFAULT 0,
                            category TEXT DEFAULT 'system',
                            created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                            FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
                        )
                    `).run();
                    db.prepare(`
                        INSERT INTO notifications (id, user_id, title, message, is_read, created_at)
                        SELECT id, user_id, title, message, is_read, created_at FROM "_temp_${tableName}"
                    `).run();
                } else if (tableName === 'password_reset_requests') {
                    db.prepare(`
                        CREATE TABLE password_reset_requests (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            user_id INTEGER NOT NULL,
                            new_password_hash TEXT NOT NULL,
                            status TEXT CHECK(status IN ('pending', 'approved', 'rejected')) DEFAULT 'pending',
                            requested_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                            reviewed_at DATETIME,
                            reviewed_by INTEGER,
                            FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
                            FOREIGN KEY (reviewed_by) REFERENCES users(id)
                        )
                    `).run();
                    db.prepare(`
                        INSERT INTO password_reset_requests (id, user_id, new_password_hash, status, requested_at, reviewed_at, reviewed_by)
                        SELECT id, user_id, new_password_hash, status, requested_at, reviewed_at, reviewed_by FROM "_temp_${tableName}"
                    `).run();
                } else if (tableName === 'document_folders') {
                    db.prepare(`
                        CREATE TABLE document_folders (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            name TEXT NOT NULL,
                            parent_id INTEGER,
                            student_id INTEGER,
                            category TEXT,
                            created_by INTEGER,
                            created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                            updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                            FOREIGN KEY (parent_id) REFERENCES document_folders(id) ON DELETE CASCADE,
                            FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE CASCADE,
                            FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
                        )
                    `).run();
                    db.prepare(`
                        INSERT INTO document_folders (id, name, parent_id, student_id, category, created_by, created_at, updated_at)
                        SELECT id, name, parent_id, student_id, category, created_by, created_at, updated_at FROM "_temp_${tableName}"
                    `).run();
                }
                
                // 3. Drop temp table
                db.prepare(`DROP TABLE "_temp_${tableName}"`).run();
            }
        })();
        
        // Re-enable foreign keys
        db.pragma('foreign_keys = ON');
        console.log('Database tables foreign keys migration completed successfully.');
    }

    db.transaction(() => {
        // Drop grades and subjects tables if they exist
        db.prepare('DROP TABLE IF EXISTS grades').run();
        db.prepare('DROP TABLE IF EXISTS subjects').run();

        // 1. Users Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                username TEXT UNIQUE NOT NULL,
                password TEXT NOT NULL,
                first_name TEXT NOT NULL,
                middle_name TEXT,
                last_name TEXT NOT NULL,
                extension TEXT,
                role TEXT CHECK(role IN ('admin', 'teacher')) NOT NULL,
                email TEXT,
                phone TEXT,
                is_active INTEGER DEFAULT 1,
                avatar_url TEXT DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
            )
        `).run();

        // Migration: add is_active column to users if missing
        const userCols = db.prepare("PRAGMA table_info(users)").all();
        if (!userCols.some(c => c.name === 'is_active')) {
            db.prepare("ALTER TABLE users ADD COLUMN is_active INTEGER DEFAULT 1").run();
            console.log('Migration: added is_active column to users table');
        }
        if (!userCols.some(c => c.name === 'is_hidden')) {
            db.prepare("ALTER TABLE users ADD COLUMN is_hidden INTEGER DEFAULT 0").run();
            console.log('Migration: added is_hidden column to users table');
        }

        if (!userCols.some(c => c.name === 'two_factor_enabled')) {
            db.prepare("ALTER TABLE users ADD COLUMN two_factor_enabled INTEGER DEFAULT 0").run();
            console.log('Migration: added two_factor_enabled column to users table');
        }
        if (!userCols.some(c => c.name === 'two_factor_method')) {
            db.prepare("ALTER TABLE users ADD COLUMN two_factor_method TEXT DEFAULT NULL").run();
            console.log('Migration: added two_factor_method column to users table');
        }
        if (!userCols.some(c => c.name === 'two_factor_secret')) {
            db.prepare("ALTER TABLE users ADD COLUMN two_factor_secret TEXT DEFAULT NULL").run();
            console.log('Migration: added two_factor_secret column to users table');
        }
        if (!userCols.some(c => c.name === 'two_factor_pending_secret')) {
            db.prepare("ALTER TABLE users ADD COLUMN two_factor_pending_secret TEXT DEFAULT NULL").run();
            console.log('Migration: added two_factor_pending_secret column to users table');
        }
        if (!userCols.some(c => c.name === 'failed_login_attempts')) {
            db.prepare("ALTER TABLE users ADD COLUMN failed_login_attempts INTEGER DEFAULT 0").run();
            console.log('Migration: added failed_login_attempts column to users table');
        }
        if (!userCols.some(c => c.name === 'locked_until')) {
            db.prepare("ALTER TABLE users ADD COLUMN locked_until DATETIME DEFAULT NULL").run();
            console.log('Migration: added locked_until column to users table');
        }
        if (!userCols.some(c => c.name === 'lockout_alert_sent')) {
            db.prepare("ALTER TABLE users ADD COLUMN lockout_alert_sent INTEGER DEFAULT 0").run();
            console.log('Migration: added lockout_alert_sent column to users table');
        }
        if (!userCols.some(c => c.name === 'avatar_url')) {
            db.prepare("ALTER TABLE users ADD COLUMN avatar_url TEXT DEFAULT NULL").run();
            console.log('Migration: added avatar_url column to users table');
        }

        // 2. AcademicYears Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS academic_years (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                year_range TEXT UNIQUE NOT NULL, -- e.g., "2023-2024"
                status TEXT CHECK(status IN ('active', 'inactive')) DEFAULT 'active',
                start_date TEXT DEFAULT NULL,
                end_date TEXT DEFAULT NULL
            )
        `).run();

        const ayCols = db.prepare("PRAGMA table_info(academic_years)").all();
        if (!ayCols.some(c => c.name === 'start_date')) {
            db.prepare("ALTER TABLE academic_years ADD COLUMN start_date TEXT DEFAULT NULL").run();
            console.log('Migration: added start_date column to academic_years table');
        }
        if (!ayCols.some(c => c.name === 'end_date')) {
            db.prepare("ALTER TABLE academic_years ADD COLUMN end_date TEXT DEFAULT NULL").run();
            console.log('Migration: added end_date column to academic_years table');
        }

        // 2b. Sections Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS sections (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                grade_level INTEGER NOT NULL,
                academic_year_id INTEGER,
                FOREIGN KEY (academic_year_id) REFERENCES academic_years(id) ON DELETE CASCADE
            )
        `).run();

        // 2c. Grade Levels Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS grade_levels (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                level INTEGER UNIQUE NOT NULL,
                name TEXT NOT NULL
            )
        `).run();

        // Seed default grade levels 7 to 12 if none exist
        const existingGrades = db.prepare("SELECT COUNT(*) as count FROM grade_levels").get();
        if (existingGrades.count === 0) {
            const insertGrade = db.prepare("INSERT INTO grade_levels (level, name) VALUES (?, ?)");
            for (let g = 7; g <= 12; g++) {
                insertGrade.run(g, `Grade ${g}`);
            }
            console.log('Seeded default grade levels 7 to 12');
        }

        // 2d. Teacher Sections Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS teacher_sections (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                teacher_id INTEGER NOT NULL,
                section_id INTEGER NOT NULL,
                FOREIGN KEY (teacher_id) REFERENCES users(id) ON DELETE CASCADE,
                FOREIGN KEY (section_id) REFERENCES sections(id) ON DELETE CASCADE,
                UNIQUE(teacher_id, section_id)
            )
        `).run();

        // 3. Students Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS students (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                lrn TEXT UNIQUE NOT NULL,
                first_name TEXT NOT NULL,
                middle_name TEXT,
                last_name TEXT NOT NULL,
                extension TEXT,
                sex TEXT CHECK(sex IN ('Male', 'Female')) NOT NULL,
                birth_date DATE,
                status TEXT DEFAULT 'Enrolled', -- Enrolled, Graduated, Transferred, Dropped
                is_4ps INTEGER DEFAULT 0, -- 1 = 4Ps beneficiary, 0 = not
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
            )
        `).run();

        // Migration: add is_4ps column to students if missing
        const studentCols = db.prepare("PRAGMA table_info(students)").all();
        if (!studentCols.some(c => c.name === 'is_4ps')) {
            db.prepare("ALTER TABLE students ADD COLUMN is_4ps INTEGER DEFAULT 0").run();
            console.log('Migration: added is_4ps column to students table');
        }

        // Migration: make birth_date optional in students table
        const birthDateCol = studentCols.find(c => c.name === 'birth_date');
        if (birthDateCol && birthDateCol.notnull === 1) {
            console.log('Migration: making birth_date optional in students table');
            db.pragma('foreign_keys = OFF');
            db.transaction(() => {
                db.prepare(`
                    CREATE TABLE students_new (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        lrn TEXT UNIQUE NOT NULL,
                        first_name TEXT NOT NULL,
                        middle_name TEXT,
                        last_name TEXT NOT NULL,
                        extension TEXT,
                        sex TEXT CHECK(sex IN ('Male', 'Female')) NOT NULL,
                        birth_date DATE,
                        status TEXT DEFAULT 'Enrolled',
                        is_4ps INTEGER DEFAULT 0,
                        created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
                    )
                `).run();
                db.prepare(`
                    INSERT INTO students_new (id, lrn, first_name, middle_name, last_name, extension, sex, birth_date, status, is_4ps, created_at)
                    SELECT id, lrn, first_name, middle_name, last_name, extension, sex, birth_date, status, is_4ps, created_at FROM students
                `).run();
                db.prepare('DROP TABLE students').run();
                db.prepare('ALTER TABLE students_new RENAME TO students').run();
            })();
            db.pragma('foreign_keys = ON');
            console.log('Migration: birth_date is now optional');
        }

        // 4. Enrollments Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS enrollments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                student_id INTEGER NOT NULL,
                academic_year_id INTEGER NOT NULL,
                section_id INTEGER NOT NULL,
                grade_level INTEGER NOT NULL,
                track_strand TEXT, -- For SHS
                FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE CASCADE,
                FOREIGN KEY (academic_year_id) REFERENCES academic_years(id),
                FOREIGN KEY (section_id) REFERENCES sections(id)
            )
        `).run();

        // 8. DocumentRequirements Table (Enhanced)
        db.prepare(`
            CREATE TABLE IF NOT EXISTS document_requirements (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                description TEXT,
                category TEXT CHECK(category IN ('JHS', 'SHS')) NOT NULL,
                is_mandatory INTEGER DEFAULT 1,
                is_enabled INTEGER DEFAULT 1,
                due_date DATE,
                accepted_file_types TEXT DEFAULT 'pdf,jpg,jpeg,png',
                school_levels TEXT DEFAULT 'JHS,SHS',
                max_files INTEGER DEFAULT 1,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
            )
        `).run();

        // Safe non-destructive column migration for existing databases
        const reqCols = db.prepare("PRAGMA table_info(document_requirements)").all();
        if (!reqCols.some(c => c.name === 'max_files')) {
            db.prepare("ALTER TABLE document_requirements ADD COLUMN max_files INTEGER DEFAULT 1").run();
        }

        // 8a-2. DocumentRequirementAliases & Identification Feedback Tables
        db.prepare(`
            CREATE TABLE IF NOT EXISTS document_requirement_aliases (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                requirement_id INTEGER NOT NULL,
                alias TEXT NOT NULL,
                source TEXT CHECK(source IN ('system', 'admin_learned')) DEFAULT 'system',
                is_approved INTEGER DEFAULT 1,
                usage_count INTEGER DEFAULT 0,
                created_by INTEGER,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (requirement_id) REFERENCES document_requirements(id) ON DELETE CASCADE,
                FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL,
                UNIQUE(requirement_id, alias)
            )
        `).run();

        db.prepare(`
            CREATE TABLE IF NOT EXISTS document_identification_feedback (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                original_filename TEXT NOT NULL,
                normalized_filename TEXT NOT NULL,
                detected_requirement_id INTEGER,
                confirmed_requirement_id INTEGER NOT NULL,
                detection_method TEXT,
                detected_confidence INTEGER DEFAULT 0,
                was_overridden INTEGER DEFAULT 0,
                student_id INTEGER,
                confirmed_by INTEGER,
                learned_alias_id INTEGER,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (detected_requirement_id) REFERENCES document_requirements(id) ON DELETE SET NULL,
                FOREIGN KEY (confirmed_requirement_id) REFERENCES document_requirements(id) ON DELETE CASCADE,
                FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE SET NULL,
                FOREIGN KEY (confirmed_by) REFERENCES users(id) ON DELETE SET NULL,
                FOREIGN KEY (learned_alias_id) REFERENCES document_requirement_aliases(id) ON DELETE SET NULL
            )
        `).run();

        // 8b. DocumentFolders Table (for manual folder management)
        db.prepare(`
            CREATE TABLE IF NOT EXISTS document_folders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                parent_id INTEGER,
                student_id INTEGER,
                category TEXT,
                created_by INTEGER,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (parent_id) REFERENCES document_folders(id) ON DELETE CASCADE,
                FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE CASCADE,
                FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // 7. Documents Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS documents (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                student_id INTEGER NOT NULL,
                requirement_id INTEGER,
                file_name TEXT NOT NULL,
                file_path TEXT NOT NULL,
                document_type TEXT,
                status TEXT CHECK(status IN ('Completed','Archived')) DEFAULT 'Completed',
                retention_date DATE,
                uploaded_by INTEGER,
                file_size INTEGER DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                deleted_at DATETIME DEFAULT NULL,
                FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE CASCADE,
                FOREIGN KEY (requirement_id) REFERENCES document_requirements(id),
                FOREIGN KEY (uploaded_by) REFERENCES users(id)
            )
        `).run();

        // ── New columns on documents for template origin tracking ─────────────
        const docColsV2 = db.prepare("PRAGMA table_info(documents)").all();
        if (!docColsV2.some(c => c.name === 'template_id')) {
            db.prepare("ALTER TABLE documents ADD COLUMN template_id INTEGER DEFAULT NULL").run();
            console.log('Migration: added template_id column to documents table');
        }
        if (!docColsV2.some(c => c.name === 'template_version_id')) {
            db.prepare("ALTER TABLE documents ADD COLUMN template_version_id INTEGER DEFAULT NULL").run();
            console.log('Migration: added template_version_id column to documents table');
        }

        // 7b. DocumentTemplates Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS document_templates (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                requirement_id INTEGER,
                name TEXT NOT NULL,
                description TEXT,
                is_active INTEGER DEFAULT 1,
                created_by INTEGER,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (requirement_id) REFERENCES document_requirements(id) ON DELETE SET NULL,
                FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // 7c. TemplateVersions Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS template_versions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                template_id INTEGER NOT NULL,
                version_number INTEGER NOT NULL DEFAULT 1,
                file_name TEXT NOT NULL,
                file_path TEXT NOT NULL,
                file_size INTEGER DEFAULT NULL,
                uploaded_by INTEGER,
                is_current INTEGER DEFAULT 0,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (template_id) REFERENCES document_templates(id) ON DELETE CASCADE,
                FOREIGN KEY (uploaded_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // 7d. DocumentVersions Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS document_versions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                document_id INTEGER NOT NULL,
                version_number INTEGER NOT NULL DEFAULT 1,
                file_name TEXT NOT NULL,
                file_path TEXT NOT NULL,
                file_size INTEGER DEFAULT NULL,
                template_id INTEGER DEFAULT NULL,
                template_version_id INTEGER DEFAULT NULL,
                uploaded_by INTEGER,
                notes TEXT,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE,
                FOREIGN KEY (template_id) REFERENCES document_templates(id) ON DELETE SET NULL,
                FOREIGN KEY (template_version_id) REFERENCES template_versions(id) ON DELETE SET NULL,
                FOREIGN KEY (uploaded_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // Migration: auto-seed Version 1 for every existing document that has no versions yet
        try {
            const docsWithoutVersions = db.prepare(`
                SELECT d.id, d.file_name, d.file_path, d.file_size, d.uploaded_by, d.created_at,
                       d.template_id, d.template_version_id
                FROM documents d
                WHERE d.id NOT IN (SELECT DISTINCT document_id FROM document_versions)
                AND d.deleted_at IS NULL
            `).all();

            if (docsWithoutVersions.length > 0) {
                const seedVersionStmt = db.prepare(`
                    INSERT INTO document_versions
                        (document_id, version_number, file_name, file_path, file_size, template_id, template_version_id, uploaded_by, created_at)
                    VALUES (?, 1, ?, ?, ?, ?, ?, ?, ?)
                `);
                db.transaction(() => {
                    for (const doc of docsWithoutVersions) {
                        seedVersionStmt.run(
                            doc.id, doc.file_name, doc.file_path, doc.file_size ?? null,
                            doc.template_id ?? null, doc.template_version_id ?? null,
                            doc.uploaded_by ?? null, doc.created_at
                        );
                    }
                })();
                console.log(`[Migration] Seeded document Version 1 for ${docsWithoutVersions.length} existing documents.`);
            }
        } catch (verErr) {
            console.error('[Migration Error] Failed to seed document_versions:', verErr.message);
        }

        // 9. PrintQueue & Notifications
        db.prepare(`
            CREATE TABLE IF NOT EXISTS print_queue (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                document_id INTEGER NOT NULL,
                user_id INTEGER NOT NULL,
                added_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // 9b. PrintedDocumentHistory Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS printed_document_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                document_id INTEGER,
                student_id INTEGER,
                user_id INTEGER,
                document_name TEXT NOT NULL,
                student_name TEXT NOT NULL,
                printed_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE SET NULL,
                FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE SET NULL,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // 9c. RecentDeleted Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS recent_deleted (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                document_id INTEGER,
                student_id INTEGER,
                file_name TEXT NOT NULL,
                file_path TEXT NOT NULL,
                document_type TEXT,
                deleted_by INTEGER,
                deleted_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE SET NULL,
                FOREIGN KEY (student_id) REFERENCES students(id) ON DELETE SET NULL,
                FOREIGN KEY (deleted_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // Activity Log — records every user CRUD action for recent activities feed
        db.prepare(`
            CREATE TABLE IF NOT EXISTS activity_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER,
                action TEXT NOT NULL,       -- CREATE, UPDATE, DELETE
                entity_type TEXT NOT NULL,  -- document, student, user
                entity_id INTEGER,
                description TEXT NOT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // User History — records user account lifecycle events (admin-only view)
        db.prepare(`
            CREATE TABLE IF NOT EXISTS user_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                performed_by INTEGER,
                target_user_id INTEGER,
                action TEXT NOT NULL,        -- created, updated, deleted, deactivated, activated, reset_password_link, avatar_updated, avatar_removed
                username TEXT NOT NULL,
                full_name TEXT NOT NULL,
                role TEXT NOT NULL,
                details TEXT,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (performed_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();
        try { db.prepare('ALTER TABLE user_history ADD COLUMN details TEXT').run(); } catch (_) {}

        db.prepare(`
            CREATE TABLE IF NOT EXISTS deleted_users_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                deleted_user_id INTEGER,           -- Keep ID for reference
                username TEXT NOT NULL,            -- Saved explicitly
                full_name TEXT NOT NULL,           -- Saved explicitly
                role TEXT NOT NULL,                -- Saved explicitly
                reason TEXT NOT NULL,              -- The reason provided
                deleted_by INTEGER,                -- Admin who did it
                deleted_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (deleted_by) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        db.prepare(`
            CREATE TABLE IF NOT EXISTS notifications (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER, -- NULL means global
                title TEXT NOT NULL,
                message TEXT NOT NULL,
                is_read INTEGER DEFAULT 0,
                category TEXT DEFAULT 'system', -- 'student', 'document', 'user', 'system'
                entity_type TEXT DEFAULT NULL,
                entity_id INTEGER DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        db.prepare(`
            CREATE TABLE IF NOT EXISTS fcm_tokens (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                token TEXT NOT NULL UNIQUE,
                updated_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // ── User Sessions (active logged-in device tracking) ──────────────────
        // Populated on login, cleaned on logout / password-change / deactivation.
        // token_hash is SHA-256 of the JWT so we never store the raw token.
        db.prepare(`
            CREATE TABLE IF NOT EXISTS user_sessions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                token_hash TEXT NOT NULL UNIQUE,
                device_id TEXT DEFAULT NULL,
                device_name TEXT DEFAULT NULL,
                platform TEXT DEFAULT NULL,
                ip_address TEXT DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                last_seen_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                remember_me INTEGER DEFAULT 1,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // ── User Biometric Tokens (for secure passwordless biometric sign-in) ──
        db.prepare(`
            CREATE TABLE IF NOT EXISTS user_biometric_tokens (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                token_hash TEXT NOT NULL UNIQUE,
                device_id TEXT DEFAULT NULL,
                device_name TEXT DEFAULT NULL,
                platform TEXT DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                last_used_at DATETIME DEFAULT NULL,
                is_active INTEGER DEFAULT 1,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // Safe additive column migration for existing user_biometric_tokens tables
        const bioCols = db.prepare('PRAGMA table_info(user_biometric_tokens)').all();
        if (!bioCols.some(c => c.name === 'device_id')) {
            db.prepare('ALTER TABLE user_biometric_tokens ADD COLUMN device_id TEXT DEFAULT NULL').run();
        }

        // ── User Two-Factor Backup Recovery Codes ───────────────────────────
        db.prepare(`
            CREATE TABLE IF NOT EXISTS user_two_factor_backup_codes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                code_hash TEXT NOT NULL,
                used_at DATETIME DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // ── User Two-Factor Email OTPs ──────────────────────────────────────
        db.prepare(`
            CREATE TABLE IF NOT EXISTS user_two_factor_otps (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                code_hash TEXT NOT NULL,
                purpose TEXT NOT NULL,
                expires_at DATETIME NOT NULL,
                attempts INTEGER DEFAULT 0,
                consumed_at DATETIME DEFAULT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // Safe additive column migrations for user_sessions (if table pre-exists without some columns)
        const sessionCols = db.prepare('PRAGMA table_info(user_sessions)').all();
        if (!sessionCols.some(c => c.name === 'device_id')) {
            db.prepare('ALTER TABLE user_sessions ADD COLUMN device_id TEXT DEFAULT NULL').run();
        }
        if (!sessionCols.some(c => c.name === 'device_name')) {
            db.prepare('ALTER TABLE user_sessions ADD COLUMN device_name TEXT DEFAULT NULL').run();
        }
        if (!sessionCols.some(c => c.name === 'platform')) {
            db.prepare('ALTER TABLE user_sessions ADD COLUMN platform TEXT DEFAULT NULL').run();
        }
        if (!sessionCols.some(c => c.name === 'ip_address')) {
            db.prepare('ALTER TABLE user_sessions ADD COLUMN ip_address TEXT DEFAULT NULL').run();
        }
        if (!sessionCols.some(c => c.name === 'last_seen_at')) {
            db.prepare("ALTER TABLE user_sessions ADD COLUMN last_seen_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))").run();
        }
        if (!sessionCols.some(c => c.name === 'remember_me')) {
            db.prepare('ALTER TABLE user_sessions ADD COLUMN remember_me INTEGER DEFAULT 1').run();
        }

        // ── User Login Logs (login/logout timestamp history) ──────────────────
        // Append-only log: login_at always set, logout_at filled on explicit logout
        // or null for sessions terminated by token expiry / deactivation.
        db.prepare(`
            CREATE TABLE IF NOT EXISTS user_login_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                username TEXT NOT NULL,
                full_name TEXT NOT NULL,
                role TEXT NOT NULL,
                platform TEXT DEFAULT NULL,
                ip_address TEXT DEFAULT NULL,
                login_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                logout_at DATETIME DEFAULT NULL,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // Safe additive column migrations for user_login_logs
        const loginLogCols = db.prepare('PRAGMA table_info(user_login_logs)').all();
        if (!loginLogCols.some(c => c.name === 'platform')) {
            db.prepare('ALTER TABLE user_login_logs ADD COLUMN platform TEXT DEFAULT NULL').run();
        }
        if (!loginLogCols.some(c => c.name === 'ip_address')) {
            db.prepare('ALTER TABLE user_login_logs ADD COLUMN ip_address TEXT DEFAULT NULL').run();
        }
        if (!loginLogCols.some(c => c.name === 'logout_at')) {
            db.prepare('ALTER TABLE user_login_logs ADD COLUMN logout_at DATETIME DEFAULT NULL').run();
        }

        // Backfill legacy NULL / empty / unknown platform values to default 'windows'
        try {
            db.prepare("UPDATE user_sessions SET platform = 'windows' WHERE platform IS NULL OR platform = '' OR platform = 'unknown'").run();
            db.prepare("UPDATE user_login_logs SET platform = 'windows' WHERE platform IS NULL OR platform = '' OR platform = 'unknown'").run();
            db.prepare("UPDATE user_sessions SET device_name = 'Windows PC' WHERE device_name IS NULL OR device_name = '' OR device_name = 'Unknown Device'").run();
        } catch (_) {}

        // Migration: add category, entity_type, entity_id column to notifications if missing
        const notifCols = db.prepare("PRAGMA table_info(notifications)").all();
        if (!notifCols.some(c => c.name === 'category')) {
            db.prepare("ALTER TABLE notifications ADD COLUMN category TEXT DEFAULT 'system'").run();
        }
        if (!notifCols.some(c => c.name === 'entity_type')) {
            db.prepare("ALTER TABLE notifications ADD COLUMN entity_type TEXT DEFAULT NULL").run();
        }
        if (!notifCols.some(c => c.name === 'entity_id')) {
            db.prepare("ALTER TABLE notifications ADD COLUMN entity_id INTEGER DEFAULT NULL").run();
        }

        // Migration: add deleted_at column to documents if missing
        const docCols = db.prepare("PRAGMA table_info(documents)").all();
        if (!docCols.some(c => c.name === 'deleted_at')) {
            db.prepare("ALTER TABLE documents ADD COLUMN deleted_at DATETIME DEFAULT NULL").run();
            console.log('Migration: added deleted_at column to documents table');
        }

        // Migration: add file_size column to documents if missing & backfill from disk
        if (!docCols.some(c => c.name === 'file_size')) {
            db.prepare("ALTER TABLE documents ADD COLUMN file_size INTEGER DEFAULT NULL").run();
            console.log('Migration: added file_size column to documents table');
        }

        try {
            const docsWithoutSize = db.prepare("SELECT id, file_path FROM documents WHERE file_size IS NULL OR file_size = 0").all();
            if (docsWithoutSize.length > 0) {
                const updateSizeStmt = db.prepare("UPDATE documents SET file_size = ? WHERE id = ?");
                db.transaction(() => {
                    for (const doc of docsWithoutSize) {
                        if (doc.file_path && fs.existsSync(doc.file_path)) {
                            try {
                                const stats = fs.statSync(doc.file_path);
                                updateSizeStmt.run(stats.size, doc.id);
                            } catch (_) {}
                        }
                    }
                })();
                console.log(`[Migration] Backfilled file_size for ${docsWithoutSize.length} documents from disk.`);
            }
        } catch (sizeErr) {
            console.error('[Migration Error] Failed to backfill file_size:', sizeErr.message);
        }

        // Migration: Backfill any documents that are soft-deleted but missing from recent_deleted
        try {
            const orphanDeleted = db.prepare(`
                SELECT d.id, d.student_id, d.file_name, d.file_path, d.document_type, d.deleted_at
                FROM documents d
                LEFT JOIN recent_deleted rd ON d.id = rd.document_id
                WHERE d.deleted_at IS NOT NULL AND rd.id IS NULL
            `).all();

            if (orphanDeleted.length > 0) {
                console.log(`[Migration] Found \${orphanDeleted.length} orphan soft-deleted documents. Backfilling into recent_deleted...`);
                const backfillStmt = db.prepare(`
                    INSERT INTO recent_deleted (document_id, student_id, file_name, file_path, document_type, deleted_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                `);
                
                db.transaction(() => {
                    for (const doc of orphanDeleted) {
                        backfillStmt.run(doc.id, doc.student_id, doc.file_name, doc.file_path, doc.document_type, doc.deleted_at);
                    }
                })();
                console.log(`[Migration] Successfully backfilled recent_deleted table.`);
            }
        } catch (migrationErr) {
            console.error('[Migration Error] Failed to backfill recent_deleted:', migrationErr.message);
        }

        // 10. Password Reset Requests Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS password_reset_requests (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                new_password_hash TEXT NOT NULL,
                status TEXT CHECK(status IN ('pending', 'approved', 'rejected')) DEFAULT 'pending',
                requested_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                reviewed_at DATETIME,
                reviewed_by INTEGER,
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
                FOREIGN KEY (reviewed_by) REFERENCES users(id)
            )
        `).run();

        // 10b. Password Reset OTPs Table (Email and Phone OTP verification)
        db.prepare(`
            CREATE TABLE IF NOT EXISTS password_reset_otps (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                otp_hash TEXT NOT NULL,
                delivery_method TEXT CHECK(delivery_method IN ('email', 'phone')) NOT NULL,
                target TEXT NOT NULL,
                is_used INTEGER DEFAULT 0,
                expires_at DATETIME NOT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // 10c. Password Reset Links Table (Admin-initiated Email Reset Links with Expiration)
        db.prepare(`
            CREATE TABLE IF NOT EXISTS password_reset_links (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                admin_id INTEGER,
                token TEXT UNIQUE NOT NULL,
                email TEXT NOT NULL,
                status TEXT CHECK(status IN ('pending', 'completed', 'expired', 'failed')) DEFAULT 'pending',
                expires_at DATETIME NOT NULL,
                completed_at DATETIME,
                expired_notified INTEGER DEFAULT 0,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
                FOREIGN KEY (admin_id) REFERENCES users(id) ON DELETE SET NULL
            )
        `).run();

        // 10d. Account Deletion Requests Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS account_deletion_requests (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER NOT NULL,
                token TEXT UNIQUE NOT NULL,
                expires_at DATETIME NOT NULL,
                created_at DATETIME DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
                FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
            )
        `).run();

        // 11. System Settings Table
        db.prepare(`
            CREATE TABLE IF NOT EXISTS system_settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL,
                updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
            )
        `).run();
        db.prepare(`
            INSERT OR IGNORE INTO system_settings (key, value)
            VALUES ('remind_teachers_due_date_enabled', 'false')
        `).run();
        db.prepare(`
            INSERT OR IGNORE INTO system_settings (key, value)
            VALUES ('remind_teachers_due_date_days', '3')
        `).run();

        // Seed Admin if not exists (only when DEFAULT_ADMIN_PASSWORD is explicitly provided)
        const defaultAdminUsername = (process.env.DEFAULT_ADMIN_USERNAME || 'admin').trim() || 'admin';
        const envAdminPassword = (process.env.DEFAULT_ADMIN_PASSWORD || '').trim();
        const adminUser = db.prepare("SELECT * FROM users WHERE username = ? OR role = 'admin'").get(defaultAdminUsername);
        if (!adminUser) {
            if (envAdminPassword) {
                const hashedPassword = bcrypt.hashSync(envAdminPassword, 10);
                db.prepare(`
                    INSERT INTO users (username, password, first_name, last_name, role)
                    VALUES (?, ?, 'System', 'Developer', 'admin')
                `).run(defaultAdminUsername, hashedPassword);
                console.log(`Default Admin created: ${defaultAdminUsername} (from environment)`);
            } else {
                console.log('[Setup] No admin account found — awaiting first-run administrator setup.');
            }
        }

        // Remove legacy hidden developer account if it still exists in the database
        const devAdminUser = db.prepare("SELECT id FROM users WHERE username = 'developer'").get();
        if (devAdminUser) {
            const fallbackAdmin = db.prepare("SELECT id FROM users WHERE role = 'admin' AND username != 'developer' ORDER BY id ASC LIMIT 1").get();
            const fallbackAdminId = fallbackAdmin ? fallbackAdmin.id : null;

            if (fallbackAdminId) {
                try { db.prepare("UPDATE documents SET uploaded_by = ? WHERE uploaded_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE document_versions SET uploaded_by = ? WHERE uploaded_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE template_versions SET uploaded_by = ? WHERE uploaded_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE document_templates SET created_by = ? WHERE created_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE document_folders SET created_by = ? WHERE created_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE activity_log SET user_id = ? WHERE user_id = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE user_history SET performed_by = ? WHERE performed_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE printed_document_history SET user_id = ? WHERE user_id = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE recent_deleted SET deleted_by = ? WHERE deleted_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE deleted_users_history SET deleted_by = ? WHERE deleted_by = ?").run(fallbackAdminId, devAdminUser.id); } catch (_) {}
            } else {
                try { db.prepare("UPDATE documents SET uploaded_by = NULL WHERE uploaded_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE document_versions SET uploaded_by = NULL WHERE uploaded_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE template_versions SET uploaded_by = NULL WHERE uploaded_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE document_templates SET created_by = NULL WHERE created_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE document_folders SET created_by = NULL WHERE created_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE activity_log SET user_id = NULL WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE user_history SET performed_by = NULL WHERE performed_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE printed_document_history SET user_id = NULL WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE recent_deleted SET deleted_by = NULL WHERE deleted_by = ?").run(devAdminUser.id); } catch (_) {}
                try { db.prepare("UPDATE deleted_users_history SET deleted_by = NULL WHERE deleted_by = ?").run(devAdminUser.id); } catch (_) {}
            }

            try { db.prepare("DELETE FROM user_sessions WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM user_login_logs WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM fcm_tokens WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM notifications WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM password_reset_requests WHERE user_id = ? OR reviewed_by = ?").run(devAdminUser.id, devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM password_reset_otps WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM password_reset_links WHERE user_id = ? OR admin_id = ?").run(devAdminUser.id, devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM account_deletion_requests WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM print_queue WHERE user_id = ?").run(devAdminUser.id); } catch (_) {}
            try { db.prepare("DELETE FROM teacher_sections WHERE teacher_id = ?").run(devAdminUser.id); } catch (_) {}

            db.prepare("DELETE FROM users WHERE id = ?").run(devAdminUser.id);
            console.log('Removed legacy developer account from database.');
        }

        // Seed default document requirements if none exist
        const existingReqs = db.prepare("SELECT COUNT(*) as count FROM document_requirements").get();
        if (existingReqs.count === 0) {
            const defaultRequirements = [
                { name: 'Report Card (SF9) - Original Copy', description: 'Original copy of School Form 9 (SF9 / Learner\'s Progress Report Card) from the previous grade level or school.', category: 'JHS', is_mandatory: 1 },
                { name: 'Report Card (SF9) - Original Copy', description: 'Original copy of School Form 9 (SF9 / Learner\'s Progress Report Card) from the previous grade level or school.', category: 'SHS', is_mandatory: 1 },
                { name: 'PSA Birth Certificate', description: 'Philippine Statistics Authority (PSA) Birth Certificate — required for incoming Grade 7, Grade 11, and Transferees.', category: 'JHS', is_mandatory: 1 },
                { name: 'PSA Birth Certificate', description: 'Philippine Statistics Authority (PSA) Birth Certificate — required for incoming Grade 7, Grade 11, and Transferees.', category: 'SHS', is_mandatory: 1 },
            ];
            const insertReq = db.prepare(`
                INSERT INTO document_requirements (name, description, category, is_mandatory, is_enabled, accepted_file_types, school_levels, max_files)
                VALUES (?, ?, ?, ?, 1, 'pdf,jpg,jpeg,png', ?, 1)
            `);
            for (const req of defaultRequirements) {
                insertReq.run(req.name, req.description, req.category, req.is_mandatory, req.category);
            }
            console.log('Default document requirements seeded');
        }

        // Seed default requirement aliases if none exist
        const existingAliases = db.prepare("SELECT COUNT(*) as count FROM document_requirement_aliases").get();
        if (existingAliases.count === 0) {
            const allReqs = db.prepare("SELECT id, name FROM document_requirements").all();
            const insertAlias = db.prepare(`
                INSERT OR IGNORE INTO document_requirement_aliases (requirement_id, alias, source, is_approved)
                VALUES (?, ?, 'system', 1)
            `);
            const aliasRules = [
                { match: ['form 137', 'sf10', 'sf 10', 'permanent record'], aliases: ['sf10', 'sf 10', 'school form 10', 'form 10', 'form 137', 'f137', 'permanent record'] },
                { match: ['form 138', 'sf9', 'sf 9', 'report card'], aliases: ['sf9', 'sf 9', 'school form 9', 'form 9', 'form 138', 'f138', 'report card', 'student report card', 'card'] },
                { match: ['birth certificate', 'psa'], aliases: ['psa', 'psa birth certificate', 'birth certificate', 'birth cert', 'nso', 'live birth'] },
                { match: ['good moral'], aliases: ['gmc', 'good moral', 'good moral certificate', 'moral certificate'] },
                { match: ['medical'], aliases: ['medical', 'medical certificate', 'med cert', 'health certificate'] },
                { match: ['2x2', 'photo', 'picture'], aliases: ['2x2', '2x2 photo', 'id photo', 'id picture'] },
            ];
            for (const req of allReqs) {
                const lower = (req.name || '').toLowerCase();
                for (const rule of aliasRules) {
                    if (rule.match.some(m => lower.includes(m))) {
                        for (const alias of rule.aliases) {
                            insertAlias.run(req.id, alias);
                        }
                    }
                }
            }
            console.log('Default document requirement aliases seeded');
        }
    })();

    // Auto-seed current and next academic years (e.g. 2025-2026 and 2026-2027)
    // and ensure exactly one year is active
    const { ensureCurrentAcademicYears } = require('../controllers/setupController');
    ensureCurrentAcademicYears();
};

module.exports = { initSchema };
