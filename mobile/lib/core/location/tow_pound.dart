/// Official facts for the "Car missing?" screen. Every value here was read from nyc.gov (NYPD "Towed Vehicles" pages and
/// 311 article KA-02055/KA-03123) on [verified]; the screen shows that date and links to the official pages, which win if
/// anything has changed. Nothing is looked up live and no plate leaves the phone: the person opens the city's own lookup.
class TowPound {
  const TowPound(
      {required this.borough, required this.address, required this.hours});
  final String borough;
  final String address;
  final List<String> hours;

  static const verified = '2026-12-01';

  /// Only the Bronx pound is listed: the app is Bronx-only for now (other boroughs ship with their rule packs).
  static const bronx = TowPound(
    borough: 'Bronx',
    address: '2444 Exterior Street, Bronx, NY 10468',
    hours: ['Mon-Fri 8:00 AM-8:00 PM', 'Saturday 8:00 AM-3:00 PM', 'Sunday closed'],
  );

  /// The pound is closed on these holidays (NYPD page).
  static const closedOn =
      'New Year\'s Day, Memorial Day, Fourth of July, Labor Day, Thanksgiving Day and Christmas Day';

  static const bring = [
    'Current vehicle registration',
    'Valid driver\'s license'
  ];

  /// Official pages. The 311 phone line is the same number the city lists for finding a towed vehicle.
  static final findTowedUri =
      Uri.parse('https://portal.311.nyc.gov/article/?kanumber=KA-02055');
  static final nypdTowPoundsUri = Uri.parse(
      'https://www.nyc.gov/site/nypd/services/vehicles-property/towed-vehicles-towpound.page');
  static final retrieveUri = Uri.parse(
      'https://www.nyc.gov/site/finance/vehicles/services-retrieve-towed-vehicle.page');
  static const phone311 = '311';

  /// Plain-language rules from the same pages. Manhattan north of 59th Street also goes to the Bronx pound.
  static const notes = [
    'Illegally parked cars are usually taken to the tow pound in the same borough. Manhattan north of 59th Street goes to the Bronx pound.',
    'A car can also be towed by a city marshal or the Sheriff for unpaid judgment debt, not only by the NYPD.',
    'You cannot pay the ticket that caused the tow at the pound. The pound takes major credit cards, cash, certified checks and money orders.',
    'If the car was not towed or relocated, the city says it may have been stolen. Report it to the police.',
  ];
}
