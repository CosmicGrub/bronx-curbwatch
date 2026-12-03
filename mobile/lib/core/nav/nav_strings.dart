import '../../l10n/app_localizations.dart';
import '../l10n/curb_l10n.dart';
import 'maneuvers.dart' show TurnKind;

/// Every word the navigation feature shows or speaks, in one injectable object.
///
/// `NavText`, `NavSession` and `NavController` stay pure Dart and testable without a BuildContext: they take a [NavStrings]
/// and default to [english]. The screen injects [current] (the active language). Spoken prompts and on-screen text come from
/// the same methods, so what a driver reads is what the phone says.
///
/// The words live in the ARB files (`nav*` keys); nothing here is a sentence. Tests can subclass this to inject a fake.
class NavStrings {
  NavStrings(this._l);

  /// English (the authoritative text). Used whenever no strings are injected, so English behaviour never changes.
  static final NavStrings english = NavStrings.forTag('en');

  /// The language the user picked in Settings.
  static NavStrings current() => NavStrings(CurbL10n.t);

  /// A specific language regardless of the current one (tests, previews).
  factory NavStrings.forTag(String tag) => NavStrings(CurbL10n.forTag(tag));

  final AppLocalizations _l;

  bool get isEnglish => _l.localeName.startsWith('en');

  // ---- distances and durations
  String feet(int n) => _l.navDistFeet(n);
  String milesWhole(int n) => _l.navDistMilesWhole(n);
  String milesDecimal(String v) => _l.navDistMilesDecimal(v);
  String get underMinute => _l.navDurationUnderMinute;
  String minutes(int n) => _l.navDurationMinutes(n);
  String hoursMinutes(int h, int m) => _l.navDurationHoursMinutes(h, m);

  // ---- instructions
  String get theRamp => _l.navTheRamp;
  String get youHaveArrived => _l.navYouHaveArrived;
  String get arriving => _l.navArriving;
  String destinationSide(int side) => side < 0 ? _l.navDestinationLeft : (side > 0 ? _l.navDestinationRight : '');

  /// The imperative for [kind]; [street] is already speakable and may be empty.
  String turn(TurnKind kind, String street, {bool walking = false}) {
    final has = street.isNotEmpty;
    switch (kind) {
      case TurnKind.depart:
        return has ? _l.navHeadOutOn(street) : (walking ? _l.navStartWalking : _l.navStartDriving);
      case TurnKind.straight:
        return has ? _l.navContinueOnto(street) : _l.navContinueStraight;
      case TurnKind.slightRight:
        return has ? _l.navBearRightOnto(street) : _l.navBearRight;
      case TurnKind.slightLeft:
        return has ? _l.navBearLeftOnto(street) : _l.navBearLeft;
      case TurnKind.right:
        return has ? _l.navTurnRightOnto(street) : _l.navTurnRight;
      case TurnKind.left:
        return has ? _l.navTurnLeftOnto(street) : _l.navTurnLeft;
      case TurnKind.sharpRight:
        return has ? _l.navSharpRightOnto(street) : _l.navSharpRight;
      case TurnKind.sharpLeft:
        return has ? _l.navSharpLeftOnto(street) : _l.navSharpLeft;
      case TurnKind.keepLeft:
        return has ? _l.navKeepLeftOnto(street) : _l.navKeepLeft;
      case TurnKind.keepRight:
        return has ? _l.navKeepRightOnto(street) : _l.navKeepRight;
      case TurnKind.uTurn:
        return _l.navUTurn;
      case TurnKind.ramp:
        return has ? _l.navTakeRampTo(street) : _l.navTakeRamp;
      case TurnKind.arrive:
        return _l.navYouHaveArrived;
    }
  }

  // ---- sentence frames
  /// "In 300 ft, turn left ...": [instruction] is lower-cased on its first letter by the caller (see [lowerFirst]).
  String announceAhead(String distance, String instruction) => _l.navAnnounceAhead(distance, instruction);
  String then(String instruction) => _l.navThen(instruction);
  String spokenDepartThen(String first, String next) => _l.navSpokenDepartThen(first, next);
  String spokenRerouting(String next) => _l.navSpokenRerouting(next);

  /// Lower-cases only the first letter, so a street name inside the sentence keeps its capitals. Some languages (Korean) put the
  /// street first; [keep] is that street, and a sentence that starts with it is left alone.
  String lowerFirst(String s, {String keep = ''}) => s.isEmpty || (keep.isNotEmpty && s.startsWith(keep)) ? s : s[0].toLowerCase() + s.substring(1);

  /// Lower-cases a phrase that follows "then". English has always lower-cased the whole phrase (street name included) and
  /// keeps doing so for byte-identical text; other languages lower-case the first letter only (see [lowerFirst]).
  String lead(String s, {String keep = ''}) => isEnglish ? s.toLowerCase() : lowerFirst(s, keep: keep);

  // ---- live notices and errors
  String get rerouting => _l.navRerouting;
  String get noRouteFound => _l.navNoRouteFound;
  String get noRoadNearby => _l.navNoRoadNearby;
  String get noRouteFromHere => _l.navNoRouteFromHere;
  String get errLoadStreetData => _l.navErrLoadStreetData;
  String get errTurnOnLocation => _l.navErrTurnOnLocation;
  String get tryAgain => _l.navTryAgain;
  String resumeTrip(String place) => _l.navResumeTrip(place);
  String get batteryTip => _l.navBatteryTip;
  String get batteryOpen => _l.navBatteryOpen;
  String get errNotNearStreet => _l.navErrNotNearStreet;
  String get errPlaceNotOnStreet => _l.navErrPlaceNotOnStreet;
  String errNoWalkRoute(String place) => _l.navErrNoWalkRoute(place);
  String errNoDriveRoute(String place) => _l.navErrNoDriveRoute(place);
  String get errSpotNotNearWalk => _l.navErrSpotNotNearWalk;
  String get errSpotNotNearDrive => _l.navErrSpotNotNearDrive;
  String get errNoWalkRouteShort => _l.navErrNoWalkRouteShort;
  String get errNoDriveRouteShort => _l.navErrNoDriveRouteShort;

  // ---- screen
  String get loading => _l.navLoading;
  String get somethingWrong => _l.navSomethingWrong;
  String get back => _l.navBack;
  String get searchHint => _l.navSearchHint;
  String get defaultDestination => _l.navDefaultDestination;
  String get openSettings => _l.pinpointOpenSettings;
  String summaryArrive(String summary, String time) => _l.navSummaryArrive(summary, time);
  String arriveEta(String time) => _l.navArriveEta(time);
  String arriveEtaStreet(String time, String street) => _l.navArriveEtaStreet(time, street);
  String accountsFor(String note) => _l.navAccountsFor(note);
  String get speedCameras => _l.navSpeedCameras;
  String get walkingDisclaimer => _l.navWalkingDisclaimer;
  String get drivingDisclaimer => _l.navDrivingDisclaimer;
  String get start => _l.navStart;
  String get end => _l.navEnd;
  String get done => _l.navDone;
  String get parkHere => _l.navParkHere;
  String get muteVoice => _l.navMuteVoice;
  String get unmuteVoice => _l.navUnmuteVoice;
  String speedLimitSemantics(int mph) => _l.navSpeedLimitSemantics(mph);
  String get voiceUnavailable => _l.languageVoiceUnavailable;

  // ---- tolls
  String tollsTotal(String total, String payment) => _l.navTollsTotal(total, payment);
  String get payEzpass => _l.navPayEzpass;
  String get payByMail => _l.navPayByMail;
  String get noTolls => _l.navNoTolls;
  String cheaperWay(String tolls, String time) => _l.navCheaperWay(tolls, time);
  String get noTollsShort => _l.navNoTollsShort;
  String extraTime(String duration) => _l.navExtraTime(duration);
  String get sameTime => _l.navSameTime;
  String get useIt => _l.navUseIt;
  String get tollFastest => _l.navTollFastest;
  String get tollBalanced => _l.navTollBalanced;
  String get tollAvoid => _l.navTollAvoid;
  String get noEzpass => _l.navNoEzpass;
  String tollRatesNote(String effective, String checked) => _l.navTollRatesNote(effective, checked);

  /// Labels the toll pricer creates in English ("Congestion toll (peak)", "Tunnel credit") are shown in this language;
  /// crossing names (Triborough Bridge and the like) are proper nouns and pass through unchanged.
  String tollItemLabel(String label) {
    final en = NavStrings.english;
    if (label == en._l.navTollCongestionPeak) return _l.navTollCongestionPeak;
    if (label == en._l.navTollCongestionOvernight) return _l.navTollCongestionOvernight;
    if (label == en._l.navTollTunnelCredit) return _l.navTollTunnelCredit;
    return label;
  }

  // ---- foreground-service notification
  String get notificationTitle => _l.navNotifTitle;
  String get notificationText => _l.navNotifText;
  String get notificationChannel => _l.navNotifChannel;
}
