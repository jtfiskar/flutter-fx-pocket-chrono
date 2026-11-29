import 'package:flutter/material.dart';
import '../models/session_setup.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';

/// Rifle / ammo / lot strip for the home page, under the energy strip.
/// Shows the setup being shot, "—" where nothing was entered; a tap opens
/// [SetupDialog].
class SetupStrip extends StatelessWidget {
  final SessionSetup setup;
  final VoidCallback onTap;

  const SetupStrip({super.key, required this.setup, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isCompact = Responsive.isCompact(context);
    return Semantics(
      button: true,
      label: 'Rifle and ammo',
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: isCompact ? 10 : 14,
              vertical: isCompact ? 8 : 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                Expanded(flex: 3, child: _cell('RIFLE', setup.rifle)),
                const SizedBox(width: 10),
                Expanded(flex: 3, child: _cell('AMMO', setup.ammo)),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: _cell('LOT', setup.lot, mono: true)),
                const SizedBox(width: 6),
                const Icon(
                  Icons.edit_outlined,
                  size: 14,
                  color: AppColors.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _cell(String label, String? value, {bool mono = false}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w600,
            color: AppColors.textTertiary,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value ?? '—',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: mono ? AppFonts.mono : null,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: value == null ? AppColors.textTertiary : AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

/// Dialog for typing the rifle, ammo and lot. All optional; clearing a
/// field removes it.
class SetupDialog extends StatefulWidget {
  final SessionSetup initial;

  /// One line under the fields saying what saving affects.
  final String note;

  final ValueChanged<SessionSetup> onConfirm;

  const SetupDialog({
    super.key,
    required this.initial,
    required this.note,
    required this.onConfirm,
  });

  @override
  State<SetupDialog> createState() => _SetupDialogState();
}

class _SetupDialogState extends State<SetupDialog> {
  late final TextEditingController _rifle;
  late final TextEditingController _ammo;
  late final TextEditingController _lot;

  @override
  void initState() {
    super.initState();
    _rifle = TextEditingController(text: widget.initial.rifle ?? '');
    _ammo = TextEditingController(text: widget.initial.ammo ?? '');
    _lot = TextEditingController(text: widget.initial.lot ?? '');
  }

  @override
  void dispose() {
    _rifle.dispose();
    _ammo.dispose();
    _lot.dispose();
    super.dispose();
  }

  void _save() {
    widget.onConfirm(
        SessionSetup(rifle: _rifle.text, ammo: _ammo.text, lot: _lot.text));
    Navigator.pop(context);
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint, {
    bool autofocus = false,
    bool last = false,
    TextCapitalization capitalization = TextCapitalization.words,
  }) {
    return TextField(
      controller: controller,
      autofocus: autofocus,
      maxLength: 60,
      textCapitalization: capitalization,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: last ? (_) => _save() : null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        counterText: '',
      ),
      style: const TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: const Text(
        'Rifle & Ammo',
        style: TextStyle(color: AppColors.textPrimary),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _field(_rifle, 'Rifle', 'e.g. Anschutz 1827', autofocus: true),
            const SizedBox(height: 8),
            _field(_ammo, 'Ammo', 'e.g. Eley Match'),
            const SizedBox(height: 8),
            _field(_lot, 'Lot', 'e.g. 307654',
                last: true, capitalization: TextCapitalization.characters),
            const SizedBox(height: 12),
            Text(
              widget.note,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textTertiary,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
