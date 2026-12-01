"""Team K: sign classification and the new reserved-space rules, built from real nfid-uabd sign text."""
import json
from pathlib import Path

import pytest

from etl import ingest_and_parse as etl
from etl import sign_classes as S

REAL = json.loads((Path(__file__).parent / "real_sign_texts.json").read_text())["texts"]


def test_every_real_unparsed_text_has_the_recorded_class_and_none_is_a_rule():
    assert len(REAL) >= 100
    for text, kind in REAL.items():
        assert etl.parse_sign_rules(text) == [], text
        assert S.classify_sign(text).kind == kind, text


def test_unknown_text_is_never_informational():
    # invented text that matches no explicit pattern must land in verify_on_sign
    for t in ["WIDGET ZONE RESERVED FOR GNOMES", "SPECIAL EVENT RIDER", "", "   ", None]:
        assert S.classify_sign(t).kind == S.VERIFY


def test_bus_panels_are_informational_but_generic_bus_stop_marker_is_not():
    assert S.classify_sign("LOCAL MTA BUS ROUTE PANEL (TEXT TO BE MODIFIED AS REQUESTED)").kind == S.INFORMATIONAL
    assert S.classify_sign("BUS STOP SIGN (BUS & HANDICAP SYMBOLS) (GENERIC PANEL)").kind == S.VERIFY


def test_description_not_available_is_verify_not_informational():
    assert S.classify_sign("DESCRIPTION NOT AVAILABLE").kind == S.VERIFY


@pytest.mark.parametrize("text,days,start,end,exempt", [
    ("STAR (SYMBOL) NYS ROAD TEST ONLY MONDAY-FRIDAY 8AM-5PM <->  ", 0b0011111, 480, 1020, []),
    ("STAR (SYMBOL) NYS ROAD TEST ONLY MONDAY WEDNESDAY FRIDAY 8AM-6PM <->", 0b0010101, 480, 1080, []),
    ("STAR (SYMBOL) NYS ROAD TEST ONLY MONDAY THURSDAY 8AM-5PM -->  ", 0b0001001, 480, 1020, []),
    ("CROSS (SYMBOL) AMBULETTE & ACCESS-A-RIDE ONLY 9AM-5PM EXCEPT SUNDAY -->", 0b0111111, 540, 1020, []),
    ("CROSS (SYMBOL) AMBULETTE & ACCESS-A-RIDE ONLY -->", 0b1111111, 0, 1440, []),
    ("CROSS (SYMBOL) AMBULETTE & ACCESS-A-RIDE ONLY 7AM-7PM ALL DAYS -->", 0b1111111, 420, 1140, []),
    ("PRESS (SYMBOL) NYP LICENSE PLATES ONLY MONDAY-FRIDAY 8AM-6PM -->  ", 0b0011111, 480, 1080, ["clergyPressOfficial"]),
    ("TRUCK (SYMBOL) FARMERS MARKET ONLY SATURDAY 6AM-5PM -->  ", 0b0100000, 360, 1020, []),
])
def test_reserved_space_signs_become_no_parking_windows(text, days, start, end, exempt):
    (r,) = etl.parse_sign_rules(text)
    assert (r.category, r.days_mask, r.start_min, r.end_min, r.permit_exempt) == ("NO_PARKING", days, start, end, exempt)
    assert S.classify_sign(text).kind == S.RULE


def test_seasonal_farmers_market_is_not_guessed():
    t = "TRUCK (SYMBOL) FARMERS MARKET ONLY JUNE 1 - NOV 30 WEDNESDAY 7AM-5PM -->  "
    assert etl.parse_sign_rules(t) == []
    c = S.classify_sign(t)
    assert c.kind == S.VERIFY and "seasonal" in c.reason
    assert S.notice_for(t)[0] == S.VERIFY


def test_seasonal_parsed_sign_gets_a_year_round_notice():
    t = "NO STANDING JUNE-AUGUST SATURDAY 10AM-5PM <->"
    assert etl.parse_sign_rules(t)  # still stored (conservative)
    kind, msg = S.notice_for(t)
    assert kind == "seasonal_year_round" and "June-August" in msg and "all year" in msg


def test_ordinary_rules_and_informational_signs_have_no_notice():
    assert S.notice_for("NO PARKING 8AM-9AM MON THURS <->") is None
    assert S.notice_for("PAY-BY-CELL LOCATOR NUMBER") is None
    assert S.notice_for("SHARED E-SCOOTER PARKING SIGN") is None
    assert S.notice_for("BACK IN ANGLE PARKING ONLY <->")[0] == S.ORIENTATION


def test_overnight_truck_sign_is_covered_by_engine_not_a_rule():
    t = "TRUCK OR TRAILER PARKING PROHIBITED 9PM-5AM"
    assert etl.parse_sign_rules(t) == [] and S.classify_sign(t).kind == S.COVERED


@pytest.mark.parametrize("text", [
    "HANDICAPPED PARKING ONLY YELLOW DELINEATOR",
    "RESERVED FOR DISABLED PERMIT HOLDERS (LOCATION PANEL)",
    "TOW AWAY ZONE W/ 3 O'CLOCK ARROW",
])
def test_unanchored_informational_words_never_hide_regulatory_text(text):
    # X-ops: PANEL / DELINEATOR / O'CLOCK ARROW patterns are unanchored; regulatory vocabulary in the same text must win.
    assert etl.parse_sign_rules(text) == []
    assert S.classify_sign(text).kind == S.VERIFY
    assert S.notice_for(text)[0] == S.VERIFY
