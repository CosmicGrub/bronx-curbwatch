"""Sign classification for the gap register (Team K): what is a sign that the rule parser did NOT turn into a rule?

Every NYC DOT sign text falls in exactly one class:

  rule                 parse_sign_rules() produced at least one rule (the app evaluates it)
  informational        carries no curb regulation (bus route/destination panels, locator numbers, arrows, delineators...)
  other_vehicle        a program sign for another vehicle type (shared e-scooters); not an instruction for a car
  covered_by_engine    regulation the rule engine already applies without a sign (overnight truck ban)
  parking_orientation  says HOW to park (back-in / head-in / parallel only); the engine does not model it
  verify_on_sign       regulatory or unreadable, and NOT represented as a rule: the app must say "verify on the sign"

Unknown stays unknown: anything not matched by an explicit pattern below falls into `verify_on_sign`, never into
`informational`. Patterns are anchored on real texts from `nfid-uabd` (see backend/tests/real_sign_texts.json).

`notice_for()` additionally returns a short user-facing note for signs that need one even though the sign was parsed
(seasonal signs are stored as year-round: the pack has no calendar months).
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Optional

try:  # run as a package (etl.sign_classes) or from the etl folder on sys.path (the ETL tests do this)
    from . import ingest_and_parse as E
except ImportError:  # pragma: no cover
    import ingest_and_parse as E  # type: ignore[no-redef]

RULE = "rule"
INFORMATIONAL = "informational"
OTHER_VEHICLE = "other_vehicle"
COVERED = "covered_by_engine"
ORIENTATION = "parking_orientation"
VERIFY = "verify_on_sign"

KINDS = (RULE, INFORMATIONAL, OTHER_VEHICLE, COVERED, ORIENTATION, VERIFY)
# Kinds that produce a user-visible notice on the block.
NOTICE_KINDS = (ORIENTATION, VERIFY)

_INFORMATIONAL = re.compile(
    r"(ROUTE|DESTINATION|LOCATION) PANEL|PAY-BY-CELL LOCATOR NUMBER|REAL TIME PUBLIC INFORMATION BOX|"
    r"^CARSHARE SIGN \(INFORMATION|OPEN STREETS \(INFORMATION SIGN\)|O'CLOCK ARROW|\bDELINEATOR\b|"
    r"^(RIGHT|LEFT) TURN SIGNAL$|^CURVE SIGN|^SPEED LIMIT \d+ SPEED CHECKED BY RADAR$|"
    r"^PAVEMENT WIDTH TRANSITION SIGN|^BIKE \(SYMBOL\)|^DAY - DAY XYY-XYY|^\"DAY\" THRU \"DAY\" XYY-XYY$|"
    r"^HUNTS POINT MARKET KEEP RIGHT$|^BJK TENNIS CENTER .* USE EXIT|^CURBSIDE EV CHARGING SIGN W/ INFORMATION$|"
    r"^NAVILENS BUS STOP|^FORDHAM PLAZA SIGN \(INFORMATIONAL\)$|^SIDEWALK CLOSED$"
)
# Defence in depth: several _INFORMATIONAL patterns are unanchored (PANEL, DELINEATOR, O'CLOCK ARROW...). If the text ALSO carries
# regulatory vocabulary that the parser did not turn into a rule, it is not informational: it falls to verify_on_sign.
_REGULATORY_WORDS = re.compile(
    r"\b(PARKING|STANDING|STOPPING|TAXI|LOADING|UNLOADING|HANDICAP\w*|DISABLED|PERMIT|AUTHORIZED|EXCEPT|"
    r"TOW(ED|ING)?|HYDRANT|FIRE ZONE|ANYTIME|RESERVED|LAYOVER|\d+\s*(AM|PM|HR|HRS|HOUR|HOURS|MIN|MINUTE|MINUTES))\b")
_OTHER_VEHICLE = re.compile(r"^SHARED E-SCOOTER (PARKING|PROGRAM|PILOT) SIGN$")
_COVERED = re.compile(r"^TRUCK OR TRAILER PARKING PROHIBITED 9PM-5AM$")
_ORIENTATION = re.compile(
    r"^(BACK IN( ANGLE| 60 DEG| 90 DEG)?|HEAD IN ANGLE|PARALLEL) PARKING ONLY")

_NOTICE_TEXT = {
    ORIENTATION: "A sign here says how to park (angle or parallel only). The app does not check it: read the sign.",
    VERIFY: "A sign here could not be read by the app. Read the sign before you leave your car.",
}


@dataclass(frozen=True)
class SignClass:
    kind: str
    reason: str

    @property
    def needs_notice(self) -> bool:
        return self.kind in NOTICE_KINDS


def classify_sign(text: Optional[str]) -> SignClass:
    """Classify one raw sign description. Never raises; empty text is verify_on_sign (nothing can be known)."""
    if not text or not str(text).strip():
        return SignClass(VERIFY, "empty sign text")
    if E.parse_sign_rules(str(text)):
        return SignClass(RULE, "parsed into one or more rules")
    t = E._normalise_sign(str(text))
    # arrows alone ("<->", "-->") never make a sign: strip them before matching and before the empty test
    core = re.sub(r"\s*(<->|<--|-->|<-|->)\s*", " ", t).strip()
    if not core:
        return SignClass(INFORMATIONAL, "orientation arrow only")
    if _COVERED.search(core):
        return SignClass(COVERED, "overnight truck ban is applied by the engine on residential streets")
    if _OTHER_VEHICLE.search(core):
        return SignClass(OTHER_VEHICLE, "shared e-scooter program sign")
    if _ORIENTATION.search(core):
        return SignClass(ORIENTATION, "angle / parallel parking requirement")
    if _INFORMATIONAL.search(core) and not _REGULATORY_WORDS.search(core):
        return SignClass(INFORMATIONAL, "no curb regulation in the text")
    if core == "DESCRIPTION NOT AVAILABLE":
        return SignClass(VERIFY, "city data has no text for this sign")
    if E._FARMERS_RE.search(core) and E._MONTH_RE.search(core):
        return SignClass(VERIFY, "seasonal reservation (months cannot be stored)")
    return SignClass(VERIFY, "regulatory or unknown text not covered by a rule or an explicit non-rule pattern")


_SEASON_RE = re.compile(
    r"\b(JAN(UARY)?|FEB(RUARY)?|MARCH?|APRIL?|MAY|JUNE?|JULY?|AUG(UST)?|SEPT?(EMBER)?|OCT(OBER)?|NOV(EMBER)?|DEC(EMBER)?)"
    r"\s*(-|THRU|TO)\s*"
    r"(JAN(UARY)?|FEB(RUARY)?|MARCH?|APRIL?|MAY|JUNE?|JULY?|AUG(UST)?|SEPT?(EMBER)?|OCT(OBER)?|NOV(EMBER)?|DEC(EMBER)?)\b")


def notice_for(text: Optional[str]) -> Optional[tuple[str, str]]:
    """(kind, user text) when the block needs a note for this sign, else None.

    Kinds: parking_orientation, verify_on_sign, or `seasonal_year_round` for a parsed sign that names months: the pack stores
    day and time windows only, so the rule is applied all year (over-cautious off season) and the notice says so.
    """
    if text:
        c = classify_sign(text)
        if c.kind == RULE:
            m = _SEASON_RE.search(E._normalise_sign(str(text)))
            if m:
                return ("seasonal_year_round",
                        f"A sign here applies only {m.group(0).title()}. The app shows it all year: read the sign.")
            return None
    else:
        c = classify_sign(text)
    if c.needs_notice:
        return (c.kind, _NOTICE_TEXT[c.kind])
    return None
