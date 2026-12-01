# CurbWatch language plan (evidence-ranked)

Owner: Team L. Status: Phase 1 research, 2026-12-01. English (US) stays the source of truth; every other language is a
machine translation produced by Claude and is NOT a certified legal translation (see STYLE_GUIDE.md, section 9).

## How the tiers were chosen

- Tier 1: the ten "designated citywide languages" the City itself must provide under Local Law 30 of 2017 (Admin. Code
  23-1101) and Executive Order 120. This is the only list with legal standing, so these ship first.
- Tier 2: large in the Census / ACS or in NYC 311 data, or named in the owner's brief, but NOT designated.
- Tier 3: small or hard to support. Listed so the decision is visible. Not scheduled.

## Ranked table

Speakers: ACS 2018 1-year, population 5+, "speak at home" (NYC and Bronx) and Limited English Proficiency (LEP, "speak
English less than very well"), as tabulated by NYC Dept. of City Planning (source A). "n/g" = the source does not give a
figure in its top-12 lists. Rank is by Tier, then NYC LEP speakers.

| # | Language | BCP-47 | Script | Dir | NYC at home | NYC LEP | Bronx at home | Bronx LEP | Tier | Evidence |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | Spanish | es | Latin | LTR | 1,879,960 | 854,727 | 634,893 | 289,546 | 1 | B, C, D, E, A |
| 2 | Chinese, Simplified (Mandarin) | zh-Hans | Han (Simplified) | LTR | 492,945 (all Chinese) | 332,487 (all Chinese) | 5,545 (all Chinese) | 3,659 (all Chinese) | 1 | B, C, D, A |
| 3 | Chinese, Traditional (Cantonese; also Mandarin/Fujianese readers) | zh-Hant | Han (Traditional) | LTR | (included above) | (included above) | (included above) | (included above) | 1 | B, C, D, A |
| 4 | Russian | ru | Cyrillic | LTR | 184,451 | 111,338 | 2,120 | 1,433 | 1 | B, C, D, A |
| 5 | Bengali | bn | Bengali | LTR | 118,861 | 62,041 | 17,766 | 10,510 | 1 | B, C, D, A |
| 6 | Haitian Creole | ht | Latin | LTR | 94,040 ("Haitian") | 37,146 | 3,265 | 1,581 | 1 | B, C, D, A |
| 7 | Korean | ko | Hangul | LTR | 60,779 | 33,194 | 1,739 | 1,289 | 1 | B, C, D, A |
| 8 | Arabic | ar | Arabic | RTL | 72,749 | 30,101 | 8,891 | 4,699 | 1 | B, C, D, A |
| 9 | French | fr | Latin | LTR | 95,568 (incl. Cajun) | 24,920 | 20,269 | 9,091 | 1 | B, C, D, A |
| 10 | Polish | pl | Latin | LTR | 51,904 | 24,122 | n/g | n/g | 1 | B, C, D, A |
| 11 | Urdu | ur | Arabic (Nastaliq in print; Naskh on Android) | RTL | n/g (Brooklyn 22,178) | 19,794 | n/g | n/g | 1 | B, C, D, A |
| 12 | Yiddish | yi | Hebrew | RTL | 98,722 ("Yiddish, Pennsylvania Dutch, other West Germanic") | 29,638 | n/g | n/g | 2 | A, owner brief |
| 13 | Italian | it | Latin | LTR | 61,533 | n/g | 5,482 | 2,113 | 2 | A, owner brief |
| 14 | West African languages (Yoruba, Twi, Igbo, other) | yo / tw / ig | Latin | LTR | 82,015 | 18,815 | 43,064 (2nd largest in the Bronx) | 10,904 | 2 (listed, not scheduled; see note 3) | A |
| 15 | Tagalog / Filipino | tl | Latin | LTR | n/g | n/g | 5,225 | 1,246 | 3 | A |
| 16 | Amharic, Somali, other Afro-Asiatic | am / so | Ethiopic / Latin | LTR | n/g | n/g | 3,719 | n/g | 3 | A |
| 17 | Vietnamese | vi | Latin | LTR | n/g | n/g | n/g | 1,201 | 3 | A |
| 18 | Hebrew | he | Hebrew | RTL | n/g | n/g | n/g (Brooklyn 21,478; Manhattan 10,149) | n/g | 3 | A |
| 19 | Hindi | hi | Devanagari | LTR | n/g (Queens 19,830) | n/g (Queens 9,357) | n/g | n/g | 3 | A |
| 20 | Punjabi, Greek, Nepali/Marathi/other Indic, Malayalam/Kannada/other Dravidian, Ukrainian/other Slavic, Japanese, Portuguese, German | pa, el, ne, ml, uk, ja, pt, de | various | LTR | borough-level only | borough-level only | n/g | n/g | 3 | A |

Totals for context (source A): NYC population 5+ 7,863,680; 48.6% speak a language other than English at home; LEP 1,761,502.
Bronx: 1,329,368; 59.0% speak another language at home (Spanish alone is 81.0% of those); LEP 349,034 (Spanish 83.0% of LEP).

### Tier 1 count

Ten designated languages = Spanish, Chinese, Russian, Bengali, Haitian Creole, Korean, Arabic, Urdu, French, Polish.
The app ships Chinese as two scripts, so Tier 1 is 11 app locales. Tier 2 adds Yiddish and Italian (13 locales). Plus
"Simple English" (en-XS, a plain-language variant of English, not a language).

## Notes and judgement calls

1. Chinese. The City's law says "Chinese". NYC 311 reports Mandarin and Cantonese as separate interpretation languages
   (source D, section III; both are in its FY2023 top ten) and its plan is internally inconsistent on whether "Chinese"
   covers both. Written Chinese is Simplified (mainland, Mandarin) or Traditional (Hong Kong, Taiwan, many Cantonese
   speakers). No source I found gives the script preference of NYC readers, so the app ships both and labels them
   "Chinese, Simplified (Mandarin)" and "Chinese, Traditional (Cantonese)". Spoken-language notes in the picker are
   guidance only; the text is written Chinese either way.
2. Polish and Urdu are on the designated list because of the Department of Education half of the formula
   (Admin. Code 23-1101(a): top six LEP languages citywide by census data, plus top four by DOE data not already
   included). Their Bronx presence is small. They ship in Tier 1 anyway because the law is the strongest evidence and
   because 311 FY2023 lists Polish in its top ten.
3. West African languages are the second largest home language in the Bronx (43,064 speakers, 10,904 LEP) and are NOT
   covered by any city designation. They are not one language (Yoruba, Twi, Igbo and others), written
   machine translation quality is much lower than for Tier 1 languages, and native readers often use English or French
   for written material. Recommendation: do not machine-translate them blindly. Ask a community partner which language
   and which phrasing set would help, then add one language at a time. Listed as Tier 2, unscheduled.
4. Yiddish and Italian are in the owner's brief and large in ACS (Yiddish is #5 at home citywide and #8 for LEP;
   Italian #10 citywide and #7 in the Bronx). They are not designated, so their machine translations carry the lowest
   confidence label until reviewed.
5. Haitian Creole is "Haitian" in the ACS table. It has no framework (Flutter) or Android Auto text support and
   no `intl` date symbols; see DESIGN.md for the fallbacks.
6. The 311 phone line serves "over 175 languages" through an interpretation service and the website translates through
   Google Translate into "more than 100 languages" (source E). The app does not try to match that. It follows the
   designated list and adds languages as review capacity exists.

## Sources (all fetched 2026-12-01)

- A. NYC Dept. of City Planning, "Top languages spoken at home / LEP, NYC and boroughs", from the U.S. Census Bureau 2018
  ACS 1-year Summary File, population 5+: https://www.nyc.gov/assets/planning/download/pdf/planning-level/nyc-population/acs/top_lang_2018sf1yr_nyc.pdf
- B. NYC Mayor's Office of Immigrant Affairs press release, 6 July 2017: Local Law 30 expands designated languages
  "from six to ten", adding Arabic, Urdu, French, Polish to Spanish, Chinese, Russian, Bengali, Haitian Creole, Korean;
  effective 1 July 2017: https://www.nyc.gov/site/immigrants/about/press-releases/20170706-release-ll30.page
- C. Local Law 30 of 2017 text (Admin. Code 23-1101(a), definition of "designated citywide languages"; Charter 15(c)(5)(v)
  requires the list to be reported each 30 June): https://www.nyc.gov/assets/immigrants/downloads/pdf/Local_Law_30.pdf
- D. NYC OTI, "311 Language Access Plan" (2024): 311 offers telephonic interpretation in "over 175 languages"; Language
  Line handled 86 languages in FY2023; top ten by volume are Spanish, Mandarin, Russian, Cantonese, Haitian Creole,
  Korean, Arabic, Bengali, French, Polish; over 96% of LEP callers ask for Spanish, Mandarin, Russian or Cantonese:
  https://www.nyc.gov/assets/oti/downloads/pdf/about/oti-311-language-access-plan-2024.pdf
- E. NYC311 knowledge article KA-03540 (phone interpretation in "more than 175 languages"; website Google Translate "more
  than 100"); lists the ten designated languages via the Language Access article: https://portal.311.nyc.gov/article/?kanumber=KA-03540
- F. NYC Dept. of Finance Language Access Plan: translated materials cover the ten LL30 languages (Arabic, Bengali,
  Chinese, French, Haitian Creole, Korean, Polish, Russian, Spanish, Urdu); the agency says it cannot translate
  "specific or personalized notices such as property tax bills or parking tickets"; phone interpretation in "more than
  300 languages": https://www.nyc.gov/assets/finance/downloads/pdf/language_access/dof_language_access_plan.pdf
- G. NYC Civic Engagement Commission and Office of Data Analytics, "Community Language Profiles" map (59 community
  districts, 2017-2021 5-year ACS; LEP and citizen-voting-age LEP): https://nyc.gov/assets/civicengagement/html/CEC-Language-Profiles-Map.html
- H. NYC DOT, parking sign definitions (No Parking / No Standing / No Stopping) and 15 ft hydrant rule, used for the
  glossary: https://www.nyc.gov/html/dot/html/motorist/parking-regulations.shtml and
  https://www.nyc.gov/html/dot/downloads/pdf/parking-regulations-sign-legend.pdf

## What I could not verify

- The ACS table (source A) could not be downloaded directly (the sandbox proxy returned 403 for `curl` on nyc.gov PDFs).
  All figures were read through the page fetcher, which returns a machine summary of the PDF. The figures are internally
  consistent (borough shares add up sensibly) but one anomaly suggests transcription risk: Manhattan shows Japanese and
  Russian with the identical count 13,049. Re-check the PDF by eye before quoting any number publicly. Rankings are
  safe, exact counts are not guaranteed.
- 2018 is the newest DCP language table I could open. The Community Language Profiles (source G) are newer
  (2017-2021 5-year) but are an interactive map whose Bronx figures I could not read. Ranks may have shifted, especially
  for Russian and Ukrainian after 2022. Re-run the research when DCP publishes a newer table.
- I did not find which languages appear on the physical parking summons or in the NYC Open Data parking violations dataset.
  Source F suggests tickets are English only. The dataset (nc67-uf89 and the violations feeds the app reads) has no
  language field, so "language in official records" reduces to the designated list plus the ACS.
- Whether Android Auto, Google TTS or the phone's system fonts support Haitian Creole and Yiddish on a given handset
  could not be tested here (no device). See DESIGN.md risks.
- The script preference of Chinese readers in the Bronx (Simplified vs Traditional) is not in any source I found.
