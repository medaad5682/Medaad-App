import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:dio/dio.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/app_state.dart';
import '../../core/services/storage_service.dart';
import '../../core/services/api_client.dart';
import '../widgets/custom_text_field.dart';
import '../../core/constants/api_constants.dart';
import '../../l10n/generated/app_localizations.dart';
import 'package:Medaad/presentation/widgets/directional_icon.dart';

class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({super.key});

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  final _formKey = GlobalKey<FormState>();

  // الحقول الأساسية
  late TextEditingController _nameController;
  late TextEditingController _phoneController;
  late TextEditingController _usernameController;
  late TextEditingController _emailController;

  bool _isLoading = false;

  final String _baseUrl = ApiConstants.baseUrl;

  @override
  void initState() {
    super.initState();
    // 1. تهيئة المتحكمات بقيم فارغة مبدئياً لتجنب الأخطاء
    _nameController = TextEditingController();
    _phoneController = TextEditingController();
    _usernameController = TextEditingController();
    _emailController = TextEditingController();

    // 2. تحميل بيانات الطالب (محلياً + AppState)
    _loadUserData();
  }

  // ✅ تحميل بيانات الطالب: AppState أولاً ثم الكاش المحلي (لا يوجد استدعاء API)
  Future<void> _loadUserData() async {
    setState(() => _isLoading = true);
    try {
      await _loadFromCacheFallback();
    } catch (e) {
      debugPrint("Error loading profile: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ✅ دالة التحميل من الكاش (الاحتياطية + AppState) المعدلة
  Future<void> _loadFromCacheFallback() async {
    var box = await StorageService.openBox('auth_box');

    // ✅ التعديل: محاولة جلب البيانات من AppState أولاً (حيث توجد بيانات init-data)
    final userData = AppState().userData;

    // الأولية لـ AppState، ثم Hive، ثم قيمة فارغة
    _nameController.text = userData?['first_name'] ??
        userData?['name'] ??
        box.get('first_name') ??
        "";

    // ✅ هنا الإصلاح الأساسي لرقم الهاتف
    _phoneController.text = userData?['phone'] ?? box.get('phone') ?? "";

    _usernameController.text =
        userData?['username'] ?? box.get('username') ?? "";

    _emailController.text = userData?['email'] ?? box.get('email') ?? "";

  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _saveChanges() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);
    try {
      var box = await StorageService.openBox('auth_box');

      Map<String, dynamic> dataToSend = {
        'firstName': _nameController.text,
        'phone': _phoneController.text,
        'username': _usernameController.text,
      };

      const String endpoint = '${ApiConstants.baseUrl}/api/windows/student/update-profile';

      // الاعتماد على ApiClient دون الحاجة لإرسال الهيدرز يدوياً
      final res = await ApiClient.instance.post(
        endpoint,
        data: dataToSend,
      );

      if (res.statusCode == 200 && res.data['success'] == true) {
        if (AppState().userData != null) {
          AppState().userData!['first_name'] = _nameController.text;
          AppState().userData!['username'] = _usernameController.text;
          AppState().userData!['phone'] = _phoneController.text;
        }

        // تحديث الكاش المحلي
        await box.put('first_name', _nameController.text);
        await box.put('username', _usernameController.text);
        await box.put('phone', _phoneController.text);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(AppLocalizations.of(context)!.profileUpdatedSuccess),
              backgroundColor: AppColors.success));
          Navigator.pop(context);
        }
      }
    } catch (e) {
      if (mounted) {
        String errorMsg = AppLocalizations.of(context)!.failedToUpdateProfile;
        if (e is DioException) {
          errorMsg = e.response?.data['message'] ??
              e.response?.data['error'] ??
              errorMsg;
        }
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(errorMsg), backgroundColor: AppColors.error));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.backgroundPrimary,
      body: SafeArea(
        child: Column(
          children: [
            // --- Header ---
            Padding(
              padding: const EdgeInsets.all(24.0),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.backgroundSecondary,
                        borderRadius: BorderRadius.circular(50),
                        border:
                            Border.all(color: Colors.white.withOpacity(0.05)),
                        boxShadow: const [
                          BoxShadow(color: Colors.black12, blurRadius: 4)
                        ],
                      ),
                      child: DirectionalFlip(child: Icon(LucideIcons.arrowLeft,
                          color: AppColors.accentYellow, size: 20)),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Text(
                    AppLocalizations.of(context)!.editProfileTitle,
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.5),
                  ),
                ],
              ),
            ),

            // --- Form Fields ---
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [

                      CustomTextField(
                        label: AppLocalizations.of(context)!.fullNameLabel,
                        controller: _nameController,
                        hintText: AppLocalizations.of(context)!.editFullNameHint,
                        prefixIcon: LucideIcons.user,
                        validator: (value) => value == null || value.isEmpty
                            ? AppLocalizations.of(context)!.nameRequiredValidation
                            : null,
                      ),
                      const SizedBox(height: 20),
                      CustomTextField(
                        label: AppLocalizations.of(context)!.emailLabel,
                        controller: _emailController,
                        hintText: "",
                        prefixIcon: LucideIcons.mail,
                        readOnly: true, // ✅ البريد الإلكتروني للعرض فقط ولا يمكن تعديله
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 6, left: 8, bottom: 0),
                        child: Text(
                            AppLocalizations.of(context)!.emailCannotBeChangedNotice,
                            style: TextStyle(
                                color: AppColors.textSecondary, fontSize: 11)),
                      ),
                      const SizedBox(height: 20),
                      CustomTextField(
                        label: AppLocalizations.of(context)!.phoneNumberLabel,
                        controller: _phoneController,
                        hintText: AppLocalizations.of(context)!.phoneNumberHint,
                        prefixIcon: LucideIcons.phone,
                        keyboardType: TextInputType.phone,
                        readOnly: true, // ✅ تمت الإضافة هنا لمنع التعديل
                        validator: (value) {
                          if (value == null || value.isEmpty) return null;
                          return value.length < 11
                              ? AppLocalizations.of(context)!.invalidPhoneNumberValidation
                              : null;
                        },
                      ),
                      const SizedBox(height: 20),
                      CustomTextField(
                        label: AppLocalizations.of(context)!.usernameLabel,
                        controller: _usernameController,
                        hintText: AppLocalizations.of(context)!.usernameEnglishNumbersOnlyHint,
                        prefixIcon: LucideIcons.atSign,
                        readOnly: true, // ✅ تمت الإضافة هنا لمنع التعديل
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'[a-zA-Z0-9]')),
                        ],
                        validator: (value) {
                          if (value == null || value.isEmpty)
                            return AppLocalizations.of(context)!.usernameRequiredValidation;
                          if (!RegExp(r'^[a-zA-Z0-9]+$').hasMatch(value)) {
                            return AppLocalizations.of(context)!.usernameInvalidCharsValidation;
                          }
                          return null;
                        },
                      ),

                    ],
                  ),
                ),
              ),
            ),

            Padding(
              padding: const EdgeInsets.all(24.0),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _isLoading ? null : _saveChanges,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accentYellow,
                    foregroundColor: AppColors.backgroundPrimary,
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20)),
                    elevation: 10,
                    shadowColor: AppColors.accentYellow.withOpacity(0.2),
                  ),
                  child: _isLoading
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              color: AppColors.backgroundPrimary))
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(LucideIcons.save, size: 18),
                            const SizedBox(width: 12),
                            Text(AppLocalizations.of(context)!.saveChangesButton,
                                style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                    letterSpacing: 1.0)),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDynamicList({
    required String title,
    required List<TextEditingController> controllers,
    required String hint,
    required VoidCallback onAdd,
    required Function(int) onRemove,
    required IconData icon,
    bool isNumeric = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(title,
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold)),
            InkWell(
              onTap: onAdd,
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                    color: AppColors.accentOrange.withOpacity(0.2),
                    shape: BoxShape.circle),
                child: const Icon(Icons.add,
                    color: AppColors.accentOrange, size: 18),
              ),
            )
          ],
        ),
        const SizedBox(height: 10),
        ...List.generate(controllers.length, (index) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  child: CustomTextField(
                    label: "",
                    controller: controllers[index],
                    hintText: hint,
                    prefixIcon: icon,
                    keyboardType:
                        isNumeric ? TextInputType.number : TextInputType.text,
                  ),
                ),
                const SizedBox(width: 10),
                InkWell(
                  onTap: () => onRemove(index),
                  child: const Icon(Icons.remove_circle_outline,
                      color: AppColors.error, size: 24),
                ),
              ],
            ),
          );
        }),
        if (controllers.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(AppLocalizations.of(context)!.clickPlusToAddHint,
                style: TextStyle(
                    color: Colors.white.withOpacity(0.3),
                    fontSize: 12,
                    fontStyle: FontStyle.italic)),
          ),
      ],
    );
  }
}
