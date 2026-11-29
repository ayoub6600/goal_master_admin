import 'dart:typed_data';

import 'package:goal_master_admin/features/voice/live_protocol.dart';

/// Lifts a quiet voice before it goes to the agent (owner, build 36: «اللاقط لا يشتغل بشكل كويس، فما يسمعنيش كويس»;
/// ported from FaceCar 04d7121): a gentle automatic gain — up to 4× (12 dB) when the phone is held away from the mouth,
/// down at once when the voice is loud — with a soft knee so it never clips. Silence and echo-gated frames stay as they
/// are, and the gain never adapts to room noise (below [floor]).
///
/// Round 2: applied ONLY while Captain Ayoub is quiet (the call never boosts while his voice is audible: it lifted his
/// residual echo 4× and Google took it for the player). On the earpiece a modest fixed pre-gain ([earpiecePreGain])
/// comes on when the player's voice has stayed low for a while.
class MicBoost {
  static const double target = 0.12; // speech level we aim for (RMS, 1.0 = full scale)
  static const double maxGain = 4.0;
  static const double floor = 0.006; // below this it is room noise: the gain doesn't adapt to it
  static const double earpiecePreGain = 1.5;
  static const double lowSpeech = 0.035; // a long-term speech level below this on the earpiece = held off the mouth

  double _gain = 1.0;
  double _speech = 0; // long-term level of the player's speech (frames clearly above the noise)

  /// The call is on the earpiece (or a headset): the pre-gain may apply.
  bool earpiece = false;

  double get gain => _gain;

  double get speechLevel => _speech;

  /// The lowest gain right now: [earpiecePreGain] on the earpiece once his voice has been low, else 1.
  double get preGain => earpiece && _speech > 0 && _speech < lowSpeech ? earpiecePreGain : 1.0;

  Uint8List apply(Uint8List frame) {
    final rms = pcm16Rms(frame);
    if (rms >= 0.02) _speech = _speech == 0 ? rms : _speech + (rms - _speech) * 0.03;
    if (rms >= floor) {
      final want = (target / rms).clamp(preGain, maxGain);
      // Down at once (no clipping when the voice gets loud), up slowly (~1 s) so noise isn't pumped between words.
      _gain = want < _gain ? want : _gain + (want - _gain) * 0.05;
    }
    if (_gain < preGain) _gain = preGain;
    if (_gain <= 1.01 || rms == 0) return frame;
    final src = ByteData.sublistView(frame);
    final out = ByteData(frame.length);
    const knee = 24576.0; // soft knee above ~75 % of full scale
    for (var i = 0; i + 1 < frame.length; i += 2) {
      var v = src.getInt16(i, Endian.little) * _gain;
      if (v > knee) v = knee + (v - knee) * 0.25;
      if (v < -knee) v = -knee + (v + knee) * 0.25;
      out.setInt16(i, v.clamp(-32767, 32767).round(), Endian.little);
    }
    return out.buffer.asUint8List();
  }
}
