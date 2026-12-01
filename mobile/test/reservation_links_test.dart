import 'package:bronx_curbwatch/core/sync/reservation_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('SpotHero link is https on spothero.com with coordinates', () {
    final u = ReservationLinks.spotHero(40.82882, -73.926474);
    expect(u.toString(), 'https://spothero.com/search?latitude=40.828820&longitude=-73.926474');
  });

  test('ParkWhiz link uses the documented lat/lng web-link parameters', () {
    final u = ReservationLinks.parkWhiz(40.82882, -73.926474);
    expect(u.toString(), 'https://www.parkwhiz.com/?lat=40.828820&lng=-73.926474');
  });

  test('negative and tiny coordinates keep their sign and precision', () {
    expect(ReservationLinks.parkWhiz(-0.5, -0.000001).queryParameters, {'lat': '-0.500000', 'lng': '-0.000001'});
  });

  test('open launches allowed hosts and passes the result through', () async {
    Uri? got;
    final ok = await ReservationLinks.open(ReservationLinks.spotHero(40.8, -73.9), launcher: (u) async {
      got = u;
      return true;
    });
    expect(ok, isTrue);
    expect(got!.host, 'spothero.com');
    final no = await ReservationLinks.open(ReservationLinks.parkWhiz(40.8, -73.9), launcher: (u) async => false);
    expect(no, isFalse);
  });

  test('open refuses other hosts and non-https without calling the launcher', () async {
    var calls = 0;
    Future<bool> l(Uri u) async {
      calls++;
      return true;
    }

    expect(await ReservationLinks.open(Uri.parse('https://evil.example/search'), launcher: l), isFalse);
    expect(await ReservationLinks.open(Uri.parse('http://spothero.com/search'), launcher: l), isFalse);
    expect(await ReservationLinks.open(Uri.parse('tel:911'), launcher: l), isFalse);
    expect(calls, 0);
  });

  test('open swallows launcher errors', () async {
    expect(await ReservationLinks.open(ReservationLinks.spotHero(40.8, -73.9), launcher: (u) async => throw Exception('no handler')), isFalse);
  });
}
