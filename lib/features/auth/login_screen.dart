import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/brand.dart';
import '../../core/phone.dart';
import '../../core/theme.dart';
import '../../services/firebase/auth_service.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Phone number + password (no SMS/OTP). Register = name, number, password
/// and an invite code (empty for the very first account, who becomes admin).
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _password = TextEditingController();
  final _invite = TextEditingController();
  bool _register = false;
  bool _busy = false;
  bool _obscure = true;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _password.dispose();
    _invite.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    final auth = ref.read(authServiceProvider);
    // This screen is replaced as soon as Firebase signs in, so keep the
    // app-level container instead of `ref`.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      if (_register) {
        await auth.register(
          name: _name.text,
          phone: _phone.text,
          password: _password.text,
          inviteCode: _invite.text,
        );
        final uid = auth.currentUser?.uid;
        if (uid != null) container.invalidate(membershipProvider(uid));
      } else {
        await auth.signIn(phone: _phone.text, password: _password.text);
      }
    } on AuthException catch (e) {
      showGlobalSnack(e.message, error: true);
    } catch (e) {
      showGlobalSnack('Something went wrong: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? RaabtaColors.darkMuted : RaabtaColors.muted;
    return Scaffold(
      body: Container(
        decoration: brandBackground(context),
        child: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
            children: [
              const SizedBox(height: 8),
              const Center(child: RaabtaWordmark(size: 50)),
              const SizedBox(height: 10),
              Center(
                child: Text('Hr Dil ka raabta',
                    style: TextStyle(fontSize: 15, color: dark ? RaabtaColors.peach : RaabtaColors.muted)),
              ),
              const SizedBox(height: 32),
              Text(_register ? 'Create account' : 'Welcome back',
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(
                _register
                    ? 'Choose your phone number and a password. Friends will find you by this number.'
                    : 'Log in with your phone number and password.',
                style: TextStyle(fontSize: 14.5, height: 1.45, color: muted),
              ),
              const SizedBox(height: 28),
              if (_register) ...[
                _label('Your name'),
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 40,
                  decoration: const InputDecoration(hintText: 'e.g. Usman Malik', counterText: ''),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter your name' : null,
                ),
                const SizedBox(height: 16),
              ],
              _label('Phone number'),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumber],
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ \-]'))],
                decoration: const InputDecoration(
                  hintText: '0300 1234567',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
                validator: (v) => PhoneNumbers.normalize(v ?? '') == null ? 'Enter a valid number, e.g. 0300 1234567' : null,
              ),
              const SizedBox(height: 16),
              _label('Password'),
              TextFormField(
                controller: _password,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                decoration: InputDecoration(
                  hintText: 'At least 8 characters',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Password dikhayein' : 'Password chhupayein',
                    icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                validator: (v) => (v == null || v.length < 8) ? 'At least 8 characters' : null,
              ),
              if (_register) ...[
                const SizedBox(height: 16),
                _label('Invite code'),
                TextFormField(
                  controller: _invite,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(hintText: 'e.g. YAAR-7K2Q9'),
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.isNotEmpty && t.length < 6) return 'Enter the full code';
                    return null;
                  },
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 4),
                  child: Text(
                    'Enter the code your admin gave you. First account of the group? Leave it empty — you will become the admin.',
                    style: TextStyle(fontSize: 12, color: muted, height: 1.4),
                  ),
                ),
              ],
              const SizedBox(height: 28),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))
                    : Text(_register ? 'Create account' : 'Login'),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: _busy ? null : () => setState(() => _register = !_register),
                child: Text(_register ? 'Already have an account? Log in' : 'Create a new account'),
              ),
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: dark ? RaabtaColors.darkInBubble : const Color(0xFFE6F4EA),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.lock_outline, size: 18),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Your security key is created and kept only on this phone. Messages, photos and contacts are never stored on a server.',
                        style: TextStyle(fontSize: 12.5, height: 1.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6, left: 2),
        child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      );
}
