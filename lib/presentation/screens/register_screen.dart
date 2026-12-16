import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'dart:math' show sin, pi;
import 'package:url_launcher/url_launcher.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/services/crash_reporter.dart'; // 🪟 بديل Crashlytics
import '../../core/constants/app_colors.dart';
import 'login_screen.dart';
import '../../core/constants/api_constants.dart';
import '../../core/services/api_client.dart';
import '../../core/utils/input_sanitizer.dart';
import '../../l10n/generated/app_localizations.dart';
import 'package:Medaad/presentation/widgets/directional_icon.dart';
import 'otp_verification_screen.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen>
    with SingleTickerProviderStateMixin {
  // Controllers
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  // Focus Nodes
  final _nameFocus = FocusNode();
  final _phoneFocus = FocusNode();
  final _userFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _passFocus = FocusNode();
  final _confirmPassFocus = FocusNode();

  final String _baseUrl = ApiConstants.baseUrl;
  bool _isLoading = false;
  String? _errorMessage;

  // ── زر الدعم الفني (واتساب) ─────────────────────────────────────────────
  /// رقم الدعم بالصيغة الدولية بلا صفر أو "+" (مصر: 01559725404 → 201559725404).
  static const String _supportPhone = '201559725404';

  /// قطر الزر.
  static const double _supportButtonSize = 46;

  /// يحرّك اهتزاز الزر. يُشغَّل عند أي خطأ يرجع من السيرفر (انظر
  /// [_shakeSupportButton]) ليلفت نظر المستخدم لوجود دعم فني.
  late final AnimationController _supportShake;

  /// اهتزاز الزر (يمين/يسار مع ميلان خفيف، يخفت تدريجياً). آمن للاستدعاء
  /// المتكرر: كل خطأ جديد يعيد الاهتزاز من البداية.
  void _shakeSupportButton() {
    if (!mounted) return;
    _supportShake.forward(from: 0);
  }

  Future<void> _openSupportWhatsApp() async {
    final messenger = ScaffoldMessenger.of(context);
    final errorText = AppLocalizations.of(context)!.couldNotOpenWhatsapp;
    final uri = Uri.parse('https://wa.me/$_supportPhone');
    try {
      final launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) throw 'Could not launch $uri';
    } catch (_) {
      messenger.showSnackBar(
        SnackBar(content: Text(errorText), backgroundColor: Colors.red),
      );
    }
  }

  Widget _buildSupportButton() {
    final label = AppLocalizations.of(context)!.contactSupport;
    return Semantics(
      button: true,
      label: label,
      child: AnimatedBuilder(
        animation: _supportShake,
        builder: (context, child) {
          // 4 ذبذبات كاملة خلال مدة الأنيميشن، تتضاءل سعتها مع الزمن.
          final t = _supportShake.value;
          final wave = sin(t * pi * 8) * (1 - t);
          return Transform.translate(
            offset: Offset(wave * 9, 0),
            child: Transform.rotate(angle: wave * 0.14, child: child),
          );
        },
        child: Tooltip(
          message: label,
          child: Material(
            // ألوان التطبيق (تتبدل تلقائياً بين الدارك واللايت):
            // دارك = ذهبي، لايت = طوبي — نفس زر الدخول الأساسي.
            color: AppColors.accentYellow,
            shape: const CircleBorder(),
            elevation: 4,
            shadowColor: AppColors.accentYellow.withOpacity(0.4),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: _openSupportWhatsApp,
              child: SizedBox(
                width: _supportButtonSize,
                height: _supportButtonSize,
                child: Center(
                  // أيقونة موظف الدعم الفني (شخص بسماعة رأس)
                  child: Icon(
                    Icons.support_agent,
                    color: AppColors.backgroundPrimary,
                    size: _supportButtonSize * 0.6,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _supportShake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    CrashReporter.instance.log("Entered Register Screen");
    // تحديث الواجهة عند تغيير التركيز
    for (var node in [
      _nameFocus,
      _phoneFocus,
      _userFocus,
      _emailFocus,
      _passFocus,
      _confirmPassFocus
    ]) {
      node.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _nameFocus.dispose();
    _phoneFocus.dispose();
    _userFocus.dispose();
    _emailFocus.dispose();
    _passFocus.dispose();
    _confirmPassFocus.dispose();
    _supportShake.dispose();
    super.dispose();
  }

  Future<void> _handleRegister() async {
    setState(() => _errorMessage = null);

    final name = _nameController.text.trim();
    final phone = stripInvisible(_phoneController.text);
    final username = stripInvisible(_usernameController.text);
    final email = sanitizeEmail(_emailController.text);
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    // Validation
    if (name.isEmpty || username.isEmpty || email.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = AppLocalizations.of(context)!.registerAllFieldsRequired);
      return;
    }

    final usernameRegex = RegExp(r'^[a-zA-Z0-9]+$');
    if (!usernameRegex.hasMatch(username)) {
      setState(() =>
          _errorMessage = AppLocalizations.of(context)!.registerUsernameInvalid);
      return;
    }

    if (!emailRegex.hasMatch(email)) {
      setState(() => _errorMessage = AppLocalizations.of(context)!.emailInvalid);
      return;
    }

    final phoneRegex = RegExp(r'^01[0-9]{9}$');
    if (phone.isNotEmpty && !phoneRegex.hasMatch(phone)) {
      setState(() =>
          _errorMessage = AppLocalizations.of(context)!.registerPhoneInvalid);
      return;
    }

    if (password.length < 6) {
      setState(() => _errorMessage = AppLocalizations.of(context)!.registerPasswordTooShort);
      return;
    }

    if (password != confirmPassword) {
      setState(() => _errorMessage = AppLocalizations.of(context)!.registerPasswordMismatch);
      return;
    }

    // 🆕 Step 1: request an OTP email for this address, then hand off to the
    // OTP screen. Account creation itself happens after the code is verified.
    setState(() => _isLoading = true);

    try {
      final response = await ApiClient.instance.post(
        '$_baseUrl/api/windows/auth/send-otp',
        data: {
          'email': email,
          'purpose': 'signup',
          'username': username,
          'phone': phone.isEmpty ? null : phone,
        },
        options: Options(
          validateStatus: (status) => status! < 500,
        ),
      );

      final data = response.data;

      if (response.statusCode == 200 && data['success'] == true) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(AppLocalizations.of(context)!.otpSentMessage),
              backgroundColor: AppColors.success,
            ),
          );
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => OtpVerificationScreen(
                email: email,
                registrationData: {
                  'firstName': name,
                  'username': username,
                  'phone': phone.isEmpty ? null : phone,
                  'password': password,
                },
              ),
            ),
          );
        }
      } else {
        setState(
            () => _errorMessage = data['message'] ?? AppLocalizations.of(context)!.otpSendFailedDefault);
        _shakeSupportButton(); // السيرفر رجّع خطأ
      }
    } catch (e, stack) {
      CrashReporter.instance.recordError(e, stack);
      setState(() => _errorMessage = AppLocalizations.of(context)!.connectionError);
      _shakeSupportButton(); // فشل الاتصال أو خطأ 5xx من السيرفر
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.backgroundPrimary,
      body: SafeArea(
        // Stack: الزر عائم فوق المحتوى وثابت مكانه أثناء التمرير.
        child: Stack(
          fit: StackFit.expand, // نفس قيود الـ body الأصلية للـ scroll
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.all(32.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 16),

                  // Back Button
                  GestureDetector(
                    onTap: () => Navigator.pop(context),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color: AppColors.backgroundSecondary,
                        borderRadius: BorderRadius.circular(50),
                        border: Border.all(
                            color: AppColors.textSecondary.withOpacity(0.1)),
                      ),
                      child: DirectionalFlip(child: Icon(LucideIcons.arrowLeft,
                          color: AppColors.accentYellow, size: 20)),
                    ),
                  ),

                  // Header
                  Text(
                    AppLocalizations.of(context)!.createAccount,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    AppLocalizations.of(context)!.registerSubtitle,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: AppColors.accentYellow,
                      letterSpacing: 2.0,
                    ),
                  ),
                  const SizedBox(height: 32),

                  // Error Display
                  if (_errorMessage != null)
                    Container(
                      padding: const EdgeInsets.all(12),
                      margin: const EdgeInsets.only(bottom: 20),
                      decoration: BoxDecoration(
                        color: AppColors.error.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.error.withOpacity(0.3)),
                      ),
                      child: Row(
                        children: [
                          Icon(LucideIcons.alertCircle,
                              color: AppColors.error, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style:
                                  TextStyle(color: AppColors.error, fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // --- Form Fields ---

                  _buildInputLabel(AppLocalizations.of(context)!.fullNameLabel),
                  const SizedBox(height: 4),
                  _buildTextField(
                    controller: _nameController,
                    focusNode: _nameFocus,
                    hint: AppLocalizations.of(context)!.fullNameHint,
                    icon: LucideIcons.user,
                  ),
                  const SizedBox(height: 16),

                  _buildInputLabel(AppLocalizations.of(context)!.phoneNumberOptionalLabel),
                  const SizedBox(height: 4),
                  _buildTextField(
                    controller: _phoneController,
                    focusNode: _phoneFocus,
                    hint: AppLocalizations.of(context)!.phoneNumberHint,
                    icon: LucideIcons.phone,
                    inputType: TextInputType.phone,
                  ),
                  const SizedBox(height: 16),

                  _buildInputLabel(AppLocalizations.of(context)!.usernameEnglishOnlyLabel),
                  const SizedBox(height: 4),
                  _buildTextField(
                    controller: _usernameController,
                    focusNode: _userFocus,
                    hint: AppLocalizations.of(context)!.usernameHint,
                    icon: LucideIcons.atSign,
                  ),
                  const SizedBox(height: 16),

                  _buildInputLabel(AppLocalizations.of(context)!.emailLabel),
                  const SizedBox(height: 4),
                  _buildTextField(
                    controller: _emailController,
                    focusNode: _emailFocus,
                    hint: AppLocalizations.of(context)!.emailHint,
                    icon: LucideIcons.mail,
                    inputType: TextInputType.emailAddress,
                  ),
                  const SizedBox(height: 16),

                  _buildInputLabel(AppLocalizations.of(context)!.passwordLabel),
                  const SizedBox(height: 4),
                  _buildTextField(
                    controller: _passwordController,
                    focusNode: _passFocus,
                    hint: "••••••",
                    icon: LucideIcons.lock,
                    isPassword: true,
                  ),
                  const SizedBox(height: 16),

                  _buildInputLabel(AppLocalizations.of(context)!.confirmPasswordLabel),
                  const SizedBox(height: 4),
                  _buildTextField(
                    controller: _confirmPasswordController,
                    focusNode: _confirmPassFocus,
                    hint: "••••••",
                    icon: LucideIcons.lock,
                    isPassword: true,
                  ),
                  const SizedBox(height: 32),

                  // Submit Button
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _handleRegister,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.accentYellow,
                        foregroundColor: AppColors.backgroundPrimary,
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        elevation: 10,
                      ),
                      child: _isLoading
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.backgroundPrimary))
                          : Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  AppLocalizations.of(context)!.createAccount,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                    letterSpacing: 1.0,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                DirectionalFlip(child: Icon(LucideIcons.arrowRight, size: 18)),
                              ],
                            ),
                    ),
                  ),

                  const SizedBox(height: 32),

                  // Footer
                  Center(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          AppLocalizations.of(context)!.alreadyHaveAccount,
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                        ),
                        GestureDetector(
                          onTap: () {
                            Navigator.pushReplacement(
                              context,
                              MaterialPageRoute(
                                  builder: (context) => const LoginScreen()),
                            );
                          },
                          child: Text(
                            AppLocalizations.of(context)!.signIn,
                            style: TextStyle(
                              color: AppColors.accentYellow,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              decoration: TextDecoration.underline,
                              decorationColor: AppColors.accentYellow,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
            PositionedDirectional(
              top: 48,
              end: 16,
              child: _buildSupportButton(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputLabel(String label) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          color: AppColors.accentYellow,
          fontSize: 10,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.5,
        ),
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required FocusNode focusNode,
    required String hint,
    required IconData icon,
    bool isPassword = false,
    TextInputType inputType = TextInputType.text,
  }) {
    final isActive = controller.text.isNotEmpty || focusNode.hasFocus;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.backgroundSecondary,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: focusNode.hasFocus
              ? AppColors.accentYellow.withOpacity(0.5)
              : AppColors.textSecondary.withOpacity(0.1),
        ),
      ),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        obscureText: isPassword,
        keyboardType: inputType,
        style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
        cursorColor: AppColors.accentYellow,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: AppColors.textSecondary.withOpacity(0.5)),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding:
              const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
          prefixIcon: Icon(
            icon,
            size: 18,
            color: isActive ? AppColors.accentYellow : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}
