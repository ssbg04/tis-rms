import 'package:dio/dio.dart';
import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:socket_io_client/socket_io_client.dart' as io;
import '../../core/network/api_constants.dart';
import '../entities/student_model.dart';
import '../entities/dashboard_models.dart' show RecentActivity;

/// Paginated student list returned from the API.
class StudentPage {
  final List<StudentModel> students;
  final int total;
  final int page;
  final int limit;
  final int totalPages;

  const StudentPage({
    required this.students,
    required this.total,
    required this.page,
    required this.limit,
    required this.totalPages,
  });

  factory StudentPage.fromJson(Map<String, dynamic> json) {
    final pagination = json['pagination'] as Map<String, dynamic>;
    return StudentPage(
      students: (json['students'] as List)
          .map((s) => StudentModel.fromJson(s as Map<String, dynamic>))
          .toList(),
      total: (pagination['total'] as num).toInt(),
      page: (pagination['page'] as num).toInt(),
      limit: (pagination['limit'] as num).toInt(),
      totalPages: (pagination['totalPages'] as num).toInt(),
    );
  }
}

class StudentRepository {
  final Dio _dio = ApiConstants.createDio();

  io.Socket? _socket;
  final StreamController<void> _studentUpdateController =
      StreamController.broadcast();

  Stream<void> get onStudentChanged => _studentUpdateController.stream;

  StudentRepository() {
    _initRealTimeSocket();
  }

  Future<Options> _getAuthOptions() async {
    final token = await ApiConstants.getAuthToken();
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  String _extractErrorMessage(dynamic error, String fallback) {
    return ApiConstants.extractErrorMessage(error, fallback);
  }

  // ----------------------------------------------------------------
  // Initialize WebSocket for Real-Time LAN Sync
  // ----------------------------------------------------------------
  void _initRealTimeSocket() async {
    final token = await ApiConstants.getAuthToken();

    // Assumes your ApiConstants.baseUrl looks like 'http://192.168.1.10:3000/api'
    // Sockets usually connect to the root domain 'http://192.168.1.10:3000'
    final socketUrl = ApiConstants.baseUrl.replaceAll('/api', '');

    _socket = io.io(
      socketUrl,
      io.OptionBuilder()
          .setTransports(['websocket'])
          .setAuth({
            'token': token,
          }) // Pass token for secure backend verification
          .disableAutoConnect()
          .build(),
    );

    _socket?.connect();

    _socket?.onConnect((_) {
      debugPrint('Real-time sync connected to LAN server');
    });

    // Listen for database changes broadcasted by the Node.js server
    _socket?.on('student_added', (_) => _studentUpdateController.add(null));
    _socket?.on('student_updated', (_) => _studentUpdateController.add(null));
    _socket?.on('student_deleted', (_) => _studentUpdateController.add(null));
  }

  void dispose() {
    _socket?.dispose();
    _studentUpdateController.close();
  }

  // ----------------------------------------------------------------
  // Fetch paginated students with optional search + filters
  // ----------------------------------------------------------------
  Future<StudentPage> getStudents({
    String search = '',
    int page = 1,
    int limit = 10,
    String gradeLevel = '',
    String status = '',
    String section = '',
    String schoolYear = '',
    String is4ps = '',
    String lrn = '',
    String sortBy = '',
    String sortOrder = '',
  }) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.get(
        '/students',
        queryParameters: {
          if (search.trim().isNotEmpty) 'search': search.trim(),
          if (gradeLevel.trim().isNotEmpty) 'gradeLevel': gradeLevel.trim(),
          if (status.trim().isNotEmpty) 'status': status.trim(),
          if (section.trim().isNotEmpty) 'section': section.trim(),
          if (schoolYear.trim().isNotEmpty) 'schoolYear': schoolYear.trim(),
          if (is4ps.trim().isNotEmpty) 'is4ps': is4ps.trim(),
          if (lrn.trim().isNotEmpty) 'lrn': lrn.trim(),
          if (sortBy.trim().isNotEmpty) 'sortBy': sortBy.trim(),
          if (sortOrder.trim().isNotEmpty) 'sortOrder': sortOrder.trim(),
          'page': page,
          'limit': limit,
        },
        options: options,
      );
      if (response.data is! Map) {
        throw Exception('Server returned an unexpected response. Please verify connection.');
      }
      final data = response.data as Map<String, dynamic>;
      if (((data['students'] as List?)?.length ?? 0) >= 25) {
        return await ApiConstants.parseInBackground(
          () => StudentPage.fromJson(data),
        );
      }
      return StudentPage.fromJson(data);
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to fetch students.'));
    }
  }

  // ----------------------------------------------------------------
  // Get single student by ID
  // ----------------------------------------------------------------
  Future<StudentModel> getStudentById(int id) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.get('/students/$id', options: options);
      if (response.data is! Map) {
        throw Exception('Server returned an unexpected response.');
      }
      return StudentModel.fromJson(response.data as Map<String, dynamic>);
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to fetch student.'));
    }
  }

  // ----------------------------------------------------------------
  // Create student — returns the newly created ID
  // ----------------------------------------------------------------
  Future<int> createStudent({
    required String lrn,
    required String firstName,
    String? middleName,
    required String lastName,
    String? extension,
    required String sex,
    required DateTime? birthDate,
    required int academicYearId,
    required int gradeLevel,
    required int sectionId,
    String? trackStrand,
    bool is4ps = false,
  }) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.post(
        '/students',
        data: {
          'lrn': lrn.trim(),
          'firstName': firstName.trim(),
          'middleName': middleName?.trim(),
          'lastName': lastName.trim(),
          'extension': extension?.trim(),
          'sex': sex,
          'birthDate': birthDate != null ?
              '${birthDate.year}-${birthDate.month.toString().padLeft(2, '0')}-${birthDate.day.toString().padLeft(2, '0')}' : null,
          'academicYearId': academicYearId,
          'gradeLevel': gradeLevel,
          'sectionId': sectionId,
          'trackStrand': trackStrand,
          'is4ps': is4ps,
        },
        options: options,
      );
      if (response.data is! Map || response.data['id'] == null) {
        throw Exception('Server did not return a valid student ID.');
      }
      return (response.data['id'] as num).toInt();
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to create student.'));
    }
  }

  // ----------------------------------------------------------------
  // Update student
  // ----------------------------------------------------------------
  Future<void> updateStudent({
    required int id,
    required String lrn,
    required String firstName,
    String? middleName,
    required String lastName,
    String? extension,
    required String sex,
    required DateTime? birthDate,
    int academicYearId = 0,
    int gradeLevel = 0,
    int sectionId = 0,
    String? trackStrand,
    String status = 'Enrolled',
    bool is4ps = false,
  }) async {
    try {
      final options = await _getAuthOptions();
      await _dio.put(
        '/students/$id',
        data: {
          'lrn': lrn.trim(),
          'firstName': firstName.trim(),
          'middleName': middleName?.trim(),
          'lastName': lastName.trim(),
          'extension': extension?.trim(),
          'sex': sex,
          'birthDate': birthDate != null ?
              '${birthDate.year}-${birthDate.month.toString().padLeft(2, '0')}-${birthDate.day.toString().padLeft(2, '0')}' : null,
          'status': status,
          'academicYearId': academicYearId,
          'gradeLevel': gradeLevel,
          'sectionId': sectionId,
          'trackStrand': trackStrand,
          'is4ps': is4ps,
        },
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to update student.'));
    }
  }

  // ----------------------------------------------------------------
  // Set student inactive (Soft delete)
  // ----------------------------------------------------------------
  Future<void> setStudentInactive(int id, StudentModel student) async {
    try {
      final options = await _getAuthOptions();
      await _dio.put(
        '/students/$id',
        data: {
          'lrn': student.lrn,
          'firstName': student.firstName,
          'middleName': student.middleName,
          'lastName': student.lastName,
          'extension': student.extension,
          'sex': student.sex,
          'birthDate': student.birthDate?.toIso8601String().split('T').first,
          'status':
              'Inactive', // Changed status to Inactive instead of deleting
          'academicYearId': student.latestEnrollment?.academicYearId ?? 0,
          'gradeLevel': student.latestGradeLevel ?? 0,
          'sectionId': student.latestEnrollment?.sectionId ?? 0,
          'trackStrand': student.latestEnrollment?.trackStrand,
          'is4ps': student.is4ps,
        },
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to update student to inactive.'));
    }
  }

  // ----------------------------------------------------------------
  // Bulk Enroll Students
  // ----------------------------------------------------------------
  Future<void> bulkEnroll({
    required List<int> studentIds,
    required int academicYearId,
    required int gradeLevel,
    required int sectionId,
    String? trackStrand,
  }) async {
    try {
      final options = await _getAuthOptions();
      await _dio.post(
        '/students/bulk-enroll',
        data: {
          'studentIds': studentIds,
          'academicYearId': academicYearId,
          'gradeLevel': gradeLevel,
          'sectionId': sectionId,
          'trackStrand': trackStrand,
        },
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to bulk enroll students.'));
    }
  }

  // ----------------------------------------------------------------
  // Bulk Graduate Students
  // ----------------------------------------------------------------
  Future<void> bulkGraduate(List<int> studentIds) async {
    try {
      final options = await _getAuthOptions();
      await _dio.put(
        '/students/bulk-graduate',
        data: {'studentIds': studentIds},
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to bulk graduate students.'));
    }
  }

  // ----------------------------------------------------------------
  // Bulk Change Status (Used for Dropped, Transferred, etc)
  // ----------------------------------------------------------------
  Future<void> bulkChangeStatus(
    List<StudentModel> students,
    String newStatus,
  ) async {
    if (students.isEmpty) return;

    try {
      final options = await _getAuthOptions();
      final studentIds = students.map((s) => s.id).toList();

      await _dio.post(
        '/students/bulk-status',
        data: {'studentIds': studentIds, 'status': newStatus},
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to perform bulk status change.'));
    }
  }

  // ----------------------------------------------------------------
  // Update Enrollment
  // ----------------------------------------------------------------
  Future<void> updateEnrollment({
    required int enrollmentId,
    required int academicYearId,
    required int gradeLevel,
    required int sectionId,
    String? trackStrand,
  }) async {
    try {
      final options = await _getAuthOptions();
      await _dio.put(
        '/students/enrollments/$enrollmentId',
        data: {
          'academicYearId': academicYearId,
          'gradeLevel': gradeLevel,
          'sectionId': sectionId,
          'trackStrand': trackStrand,
        },
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to update enrollment.'));
    }
  }

  // ----------------------------------------------------------------
  // Delete Enrollment
  // ----------------------------------------------------------------
  Future<void> deleteEnrollment(int enrollmentId) async {
    try {
      final options = await _getAuthOptions();
      await _dio.delete(
        '/students/enrollments/$enrollmentId',
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to delete enrollment.'));
    }
  }

  // ----------------------------------------------------------------
  // Add Enrollment
  // ----------------------------------------------------------------
  Future<void> addEnrollment({
    required int studentId,
    required int academicYearId,
    required int gradeLevel,
    required int sectionId,
    String? trackStrand,
  }) async {
    try {
      final options = await _getAuthOptions();
      await _dio.post(
        '/students/$studentId/enrollments',
        data: {
          'academicYearId': academicYearId,
          'gradeLevel': gradeLevel,
          'sectionId': sectionId,
          'trackStrand': trackStrand,
        },
        options: options,
      );
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to add enrollment.'));
    }
  }



  // ----------------------------------------------------------------
  // Bulk Create Students from OCR Import
  // ----------------------------------------------------------------
  /// Returns { created, skipped, failed, results }
  Future<Map<String, dynamic>> bulkCreateStudents(
    List<Map<String, dynamic>> students,
  ) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.post(
        '/students/bulk-ocr-import',
        data: {'students': students},
        options: options,
      );
      if (response.data is! Map) {
        throw Exception('Server returned an unexpected response format.');
      }
      return response.data as Map<String, dynamic>;
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to bulk import students.'));
    }
  }

  // ----------------------------------------------------------------
  // Verify Student Enrollments (Single student CSV verification)
  // ----------------------------------------------------------------
  Future<Map<String, dynamic>> verifyStudentEnrollments({
    required int studentId,
    required List<Map<String, dynamic>> enrollments,
  }) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.post(
        '/students/$studentId/verify-enrollments',
        data: {'enrollments': enrollments},
        options: options,
      );
      if (response.data is! Map) {
        throw Exception('Server returned an unexpected response format.');
      }
      return response.data as Map<String, dynamic>;
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to verify enrollments.'));
    }
  }

  // ----------------------------------------------------------------
  // Bulk Add Student Enrollments (Single student CSV import)
  // ----------------------------------------------------------------
  Future<Map<String, dynamic>> bulkAddStudentEnrollments({
    required int studentId,
    required List<Map<String, dynamic>> enrollments,
  }) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.post(
        '/students/$studentId/bulk-enrollments',
        data: {'enrollments': enrollments},
        options: options,
      );
      if (response.data is! Map) {
        throw Exception('Server returned an unexpected response format.');
      }
      return response.data as Map<String, dynamic>;
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to import enrollments.'));
    }
  }

  // ----------------------------------------------------------------
  // Fetch Student Audit / Activity Log
  // ----------------------------------------------------------------
  Future<List<RecentActivity>> getStudentActivities(int studentId) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.get(
        '/students/$studentId/activities',
        options: options,
      );
      final list = (response.data['activities'] as List?) ?? [];
      if (response.data is! Map) {
        throw Exception('Server returned an unexpected response format.');
      }
      return list
          .map((a) => RecentActivity.fromJson(a as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw Exception(_extractErrorMessage(e, 'Failed to fetch student activities.'));
    }
  }
}
