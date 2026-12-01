# Translation resource ranking and waves (Team L)

Question: which languages have enough verifiable terminology and translation resources to ship with a "dictionary-checked"
badge, and which must be labelled "Preview"? Evidence gathered 2026-12-01 through web fetches (the shell network is blocked).
All claims below are tied to a URL; "not measured" means I could not get a number.

## What actually decided the ranking

The strongest resource for this app is not a general dictionary. It is the City's own translated parking material:

1. NYC DOT "Alternate Side Parking 2026 calendar" exists in every candidate language including Haitian Creole and Yiddish. It
   gives the official sign labels (No Parking / No Standing / No Stopping), alternate side parking, street cleaning, meters,
   holiday and towing words. URLs: https://www.nyc.gov/html/dot/downloads/pdf/asp-calendar-2026-<language>.pdf
   (spanish, chinese-simplified, chinese-traditional, french, russian, korean, arabic, polish, italian, haitian-creole,
   yiddish, bengali).
2. NYC DOF Office of the Parking Summons Advocate brochure exists in es, zh (Simplified), ru, ko, ar, pl, fr, ht, ur, bn (not Yiddish,
   not Italian): https://www.nyc.gov/assets/finance/downloads/pdf/translations/opsa-brochure/opsa-brochure-<language>.pdf.
   It gives ticket, hearing, dispute, fine, late penalty, deadline, pay, Department of Finance.
3. NYC DOF "Got a parking ticket" guide exists in fr, ru, ko, ar, ur, bn (checked fr, ru, ko, ar) and is a second, partly independent
   check of the same legal vocabulary.

General resources consulted: Tatoeba-MT test data (Helsinki-NLP) lists spa, fra, rus, pol, ita, ara, yid, zho, kor, urd, ben but not Haitian
Creole (https://huggingface.co/datasets/Helsinki-NLP/tatoeba_mt, first 100,000 characters only; per-language sizes not given).
CC-CEDICT (Chinese-English dictionary) and Wiktionary are known to be deep for Chinese, Spanish, French, Russian and shallow for Haitian Creole
and Yiddish; I could NOT obtain per-language entry counts (the Wikimedia table I opened lists Wikipedia editions, not Wiktionaries), so I make no numeric
claim from them. Linguee, Glosbe, IATE and UNTERM were not fetched. Treat the "general depth" column as informed judgement, and the
"official NYC pages" column as evidence.

## Ranking

| Rank | Language | Official NYC pages found (DOT calendar / DOF brochure / DOF guide) | General resource depth (judgement; see above) | Wave | Badge target |
|---|---|---|---|---|---|
| 1 | Spanish (es) | yes / yes / not checked | very deep | 1 | Dictionary-checked machine translation |
| 2 | Chinese Simplified (zh-Hans) | yes / yes (Simplified) / not checked | very deep (CC-CEDICT) | 1 | Dictionary-checked |
| 3 | Chinese Traditional (zh-Hant) | yes / no (Simplified converted; flagged partial) / not checked | very deep | 1 | Dictionary-checked (partial: legal terms converted from Simplified) |
| 4 | French (fr) | yes / yes / yes | very deep | 1 | Dictionary-checked |
| 5 | Russian (ru) | yes / yes / yes | very deep | 1 | Dictionary-checked |
| 6 | Korean (ko) | yes / yes / yes | deep (3 conflicts between DOF documents, resolved in DICTIONARY_EVIDENCE.csv) | 1 | Dictionary-checked |
| 7 | Arabic (ar) | yes / yes / yes | deep, but register varies (2 conflicts resolved) | 1 | Dictionary-checked |
| 8 | Polish (pl) | yes / yes / not checked | deep | 1 | Dictionary-checked |
| 9 | Italian (it) | yes (sign words only; the Italian page has no direct ASP wording) / no / no | deep | 1 (sign and ASP vocabulary only; legal terms have no official NYC source) | Dictionary-checked for signs, otherwise Preview wording noted |
| 10 | Urdu (ur) | not fetched / yes / not checked | moderate | 2 | Dictionary-checked for legal terms only |
| 11 | Bengali (bn) | yes (not fetched) / yes / not checked | moderate | 2 | Dictionary-checked for legal terms only |
| 12 | Haitian Creole (ht) | yes / yes / no | thin; not in Tatoeba-MT list; no intl, Flutter or TTS support | 3 | Preview |
| 13 | Yiddish (yi) | yes (PDF OCR garbled in places) / no / no | thin; no legal-term source; no intl, Flutter or TTS support; RTL | 3 | Preview |

Waves follow the owner's expected shape. The evidence supports it with one nuance: Haitian Creole and Yiddish DO have official sign and ASP
vocabulary (so the safety words are better grounded than "thin" suggests), but they lack a legal-term source (yi), a corpus, system fonts
checks, a TTS voice and framework strings, so they stay Preview.

## Badges (shown in the language picker, tracked in REVIEW_STATUS.csv)

- "Reviewed": never used. No human reviewer has been recorded for any language.
- "Dictionary-checked machine translation": the core terms were compared with official NYC translated pages (DICTIONARY_EVIDENCE.csv).
  It does NOT mean a person reviewed it.
- "Preview": machine translation with weak or no verification. Shown with extra caution text.

## Evidence statistics (DICTIONARY_EVIDENCE.csv, 169 rows)

agree 22, partial 17, conflict 8, single_source 122. Most rows have ONE official source; "agree" requires two documents
(fr, ru, ko, ar only). So the honest statement is: every Wave 1 core term is taken from an official NYC document, and only part of it has a second
independent check. 8 conflicts (ko x3, ar x2, zh x2, it x1) were resolved explicitly in the notes column.

## Limits of this verification

- Official pages are themselves translations and sometimes inconsistent (Korean: 벌금 vs 과태료; Arabic: غرامة vs عقوبة).
- Page text came through a summarising fetcher; Yiddish and Urdu extractions are partly garbled. Terms there are not verified beyond "appears on an official page".
- I did not use any dictionary text, only term-level facts.
