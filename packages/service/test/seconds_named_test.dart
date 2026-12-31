import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:test/test.dart';

void main() {
  const unset = Duration(seconds: 30);

  test('a whole number of seconds is that long, and none is the unset '
      'time', () {
    expect(secondsNamed('45', unset: unset), const Duration(seconds: 45));
    expect(secondsNamed(null, unset: unset), unset);
  });

  for (final wrong in ['', '0', '-5', '1.5', 'soon']) {
    test('"$wrong" is refused', () {
      expect(() => secondsNamed(wrong, unset: unset), throwsFormatException);
    });
  }
}
