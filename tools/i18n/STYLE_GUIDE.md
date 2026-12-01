# CurbWatch writing and translation style guide

Owner: Team L. Applies to app_en.arb (source), app_en_XS.arb (Simple English) and every translation.
Companion files: GLOSSARY.csv (terms), REVIEW_STATUS.csv (who checked what), LANGUAGES.md (which languages and why),
string_inventory.csv (every string), DESIGN.md (how it is built).

## 1. Goal

A driver reading the app in a hurry, in their second language, must understand three things without help: can I park
here, when must I move, and what do I do about a ticket. Rules and facts never change to make text simpler. Words do.

## 2. English (US) source copy: plain by default

Target reading level: grade 6 to 8 (Flesch-Kincaid), checked by `tools/i18n/check_arb.py --readability`.
Not applied to legal citations, street names, agency names, or sign text that is quoted.

1. Short sentences. Aim for 14 words on average, never more than 25.
2. One idea per sentence. The most important fact first ("Move by 8:00 AM." before the reason).
3. Active voice, "you" for the driver. "You must move your car by 8:00 AM." Not "The vehicle must be relocated."
4. Everyday words. Use the replacements table below.
5. Explain a term once, where it first matters (the first-run screen and the Glossary row in Settings), then use it
   consistently. Do not define it in every notification.
6. Numbers as digits. Times as "8:00 AM" (or 24-hour if the user chose it). Money as "$65".
7. No idioms, no jokes, no sports or cooking metaphors. They break in translation.
8. No abbreviations in sentences except ones printed on signs (ASP, NYC, PM). Spell out "minutes", not "min", in
   notifications and spoken text. Compact UI labels (chips, tiles) may use "min" and "ft".
9. Tell people what to do next. Every error says what happened, what is safe, what to try. Never blame the user.
10. Never promise. Estimates say "estimate". Rules say "posted sign" when the sign overrides the data.

| Avoid | Use |
|---|---|
| vehicle | car (use "vehicle" only for trucks, vans and taxis together with cars) |
| relocate, vacate | move |
| prohibited, restricted | not allowed, limited |
| remit payment | pay |
| adjudicate, contest | dispute, ask for a hearing |
| infraction, citation | ticket (see Glossary: summons) |
| comply | follow the rule |
| in effect | now, starts at, ends at |
| prior to, subsequent to | before, after |
| utilize, commence, terminate | use, start, end |
| approximately | about |

## 3. Simple English mode (en-XS)

Optional locale `en_XS`, shown as "Simple English" in the language picker, stored as `lang_override = "en-XS"`.
It is an ARB that overrides only the strings where a shorter or more explained wording helps (the generated class
extends the English class, so every other string falls back to English). Differences from the default English:

- Grade 5 to 6 target. Sentences of 10 words on average.
- Terms are explained inline each time they appear in a screen's main message (for example "Alternate side parking
  (you must move your car on street-cleaning days)").
- Longer text is allowed where it removes jargon. No text may drop a rule, time, or amount.

Simple English never changes legal meaning. It reuses GLOSSARY.csv `plain_english` text. If a safety string cannot be
made simpler without losing precision, it is not overridden (it falls back to the default English).

## 4. Glossary and parking terms (the legal meaning stays precise)

Terms live in GLOSSARY.csv. Rules for use in every language:

- The three sign words are different legal things and must never be merged or swapped:
  - No Stopping: you may not stop at all. No waiting, no loading, no passenger drop-off or pick-up.
  - No Standing: you may drop off or pick up passengers. You may not wait, and you may not load or unload goods.
  - No Parking: you may load or unload goods and drop off or pick up passengers. You may not wait or park.
  (Source: NYC DOT parking regulations page and sign legend; see GLOSSARY.csv.)
- Always show the English sign wording next to the translated meaning the first time a sign appears on a screen, in
  capitals as printed ("NO STANDING"), because the physical sign is in English and the driver must match it.
- Hydrant: "within 15 feet of either side of a fire hydrant". Keep the number 15 and the unit. In metric display show
  "4.5 m" via the formatter, never retype it in a translation.
- Meter, summons, hearing, penalty, grace period: use the glossary entry. A summons is a parking ticket (the legal
  document); "ticket" and "summons" are used together on first mention then "ticket" in plain copy.
- 5-minute grace period at meters (34 RCNY 4-08) stays "5 minutes".

## 5. Never translate (do-not-translate list)

Keep exactly as written, in every language and script:

- Product and service names: Bronx CurbWatch, ParkNYC, 311, NYC311, SpotHero, ParkWhiz, OpenFreeMap, MapLibre.
- Agency and body names as proper nouns: NYC DOT, Department of Finance (DOF), OATH, NYPD, MTA, DSNY. A translated gloss
  may follow in parentheses, for example "Department of Finance (DOF)" plus the local-language description.
- Street names, intersections, neighbourhood names, borough names, place names. Do not transliterate them either.
  Suffixes such as Avenue, Street, Boulevard stay as written because they match the sign.
- License plates, state codes, summons numbers, violation codes, meter numbers, curb segment ids, phone numbers, URLs.
- Legal citations: "34 RCNY 4-08", "VTL", section signs and numbers.
- Text read from the user's ticket or a sign (OCR output). It is shown as read, never translated.
- Units abbreviations that match signs: AM, PM, ft, mi, mph, ASP.

Placeholders `{street}`, `{summons}`, `{plate}` etc. carry these values. A translation must not alter, reorder inside
the braces, or drop a placeholder.

## 6. ICU message rules (the compiler enforces some, the checker the rest)

- Source language is English; keys are lowerCamelCase from the proposed_key column of string_inventory.csv.
- One sentence or one self-contained fragment per key. Never build a sentence by concatenating keys or by `+`.
  A word that changes with a number, gender or case needs its own ICU message.
- Counts use `plural` with `=0`/`=1` only when the source has a different text for them, and always an `other`.
  Languages need more categories (ru, pl, ar: few and many; ar also zero, two). Translations must include every
  category their language requires, in the same message, with the same placeholders.
- Choices (north/south, allowed/restricted) use `select` with an `other` case.
- Placeholders are typed in app_en.arb `@key`. Dates, times, money, distances and numbers are passed in as already
  formatted `String` values produced by the app's locale-aware formatter (so Settings units and 12/24 hour apply, and
  Haitian Creole and Yiddish, which `intl` lacks, still work). Only plural counts are `int`.
- Digits: Western digits 0-9 in every language, including Arabic, Urdu and Bengali, because the signs, meters and
  tickets use them and a mismatch is a safety risk. The formatter converts.
- Gender-safe: write so the driver's gender is never needed. Use the formal "you" (usted, vous, Sie-style forms, вы,
  Korean polite 해요체, Arabic and Urdu respectful forms). Avoid past participles that agree with the speaker
  ("Estás seguro/a" becomes "Confirme"). Use imperatives and nouns. Where a language forces agreement with a thing
  (la calle, el curb) take the grammatical gender from the noun, not the user.
- No HTML, no Markdown, no `\n` inside a sentence. A deliberate line break is a separate key.
- No trailing spaces, no empty values, no machine "TODO" text.
- Translations may be longer. Leave room: the pseudo-locale test expands text 1.6 times and the layout must not overflow.
- Every key has an `@key.description` in app_en.arb when its meaning is not obvious, and `x-safety: true` in the
  `@key` metadata when the inventory flags it legal or safety critical.

## 7. Safety and legal strings

The inventory column `is_legal_or_safety_critical` marks strings that state a rule, a deadline, a fine, a move-by time,
a verdict ("Do not park"), or ticket advice. For these:

1. The translation is checked against the glossary before anything else.
2. The screen that shows them also shows the visible note `englishGovernsNote`:
   "Machine translation. If it differs from the English, the English is correct." (translated, with the English
   sentence also present beneath it when the user's language is not English).
3. They are the first strings sent for native-speaker review (REVIEW_STATUS.csv `safety_reviewed`).
4. The verdict colour, icon and the English word (ALLOWED / LIMITS / NO PARKING in the app's own label) stay visible
   so meaning never depends on translation alone. Verdicts are computed by the rule engine; language never changes them.
5. Notifications and TTS that carry a deadline are localised, but the app's About and language-picker screens carry the
   same warning once, because a notification has no room for it.

## 8. Fonts, direction and layout

- RTL (Arabic, Urdu, Yiddish): Flutter sets `Directionality` from the locale; widgets must use start/end
  (`EdgeInsetsDirectional`, `AlignmentDirectional`, `PositionedDirectional`). Numbers, street names and plates stay LTR
  inside RTL text; the framework's bidi handling does this when they are isolated as placeholders.
- Chinese, Korean, Bengali, Arabic, Urdu, Hebrew script text uses the phone's system fonts (Noto on Android) through
  Flutter's locale-aware fallback. The app bundles no fonts (size and privacy). Text must be given the locale (Flutter
  does this from `Localizations`) so Han characters pick Simplified or Traditional shapes.
- Never fix a height or width for text. Allow wrap. CJK needs about 0.6 to 0.8 times the width of English; Russian,
  Bengali, French, Spanish, Polish and Haitian Creole need 1.2 to 1.5 times.

## 9. Translation policy (honest version, also shown in the app)

- Translations are produced by Claude, an AI model (machine translation). They are not certified legal translations.
- English text is authoritative for parking rules, tickets, fines, deadlines and anything else with legal effect.
- No language is described as "official", "certified", "verified" or "approved" anywhere, in the app, store text or
  docs, until REVIEW_STATUS.csv says `certified` for every file of that language and a named certifying body is recorded.
- Native-speaker or community review is recommended before wide release, starting with the safety-critical strings.
  Suggested reviewers: NYC community-based organizations and certified translators. Reviewed text is recorded as
  `reviewed` with the reviewer's initials and date. Corrections go in the ARB with the git message "i18n(xx): ..." and
  the REVIEW_STATUS row is updated in the same change.
- Report a mistake: the About screen links to the in-app "Report a problem" path (no free text leaves the phone unless
  the user shares the diagnostics file; contract 5 is not changed by localisation).
- Do not translate: see section 5. Do not invent a legal term in a language: use the glossary phrase, or keep the English
  term with a short local-language explanation.
- The ticket OCR and audit feature reads English tickets. Its findings are localised; the quoted ticket text is not.

### About text plan (Phase 2 creates these keys; English wording below is final)

- `aboutLanguagesTitle`: "Languages"
- `aboutLanguagesBody`: "CurbWatch is written in English. Other languages are machine translations made by an AI
  model (Claude). They were not made by certified translators and may contain mistakes. The English text is the
  official wording for parking rules, tickets, fines and deadlines. If a translation and the English text disagree,
  follow the English. Check the posted sign and the NYC Department of Finance for the official rule."
- `languagePickerNotice`: "Translations are machine-made and not certified. English is correct if they differ."
- `englishGovernsNote`: "Machine translation. If it differs from the English, the English is correct."
- `simpleEnglishHint`: "Shorter words and short sentences. Same rules."

## 10. Review workflow (per language)

1. Claude generates `app_xx.arb` from `app_en.arb` using this guide and GLOSSARY.csv. Status `machine`.
2. `tools/i18n/check_arb.py` and `flutter gen-l10n` pass (keys, placeholders, ICU, no empty values).
3. Safety strings go to a native reviewer first. Status for each file moves to `reviewed` only with a name and date.
4. `certified` is reserved for a translation signed off by a qualified certifying translator or agency.
5. Any change to an English safety string re-opens every translation of it (the checker lists keys whose English
   changed since the last review, using the `x-review-hash` metadata when Phase 2 adds it).
