// Fill & Sign › Date: today's date as people write it where they are (the system's locale, medium style), such as
// "Nov 27, 2026" in the United States or "27 Nov 2026" in the United Kingdom.
//
// The web view's language is not always a valid language tag: WebKitGTK under the POSIX "C" locale (LANG=C.UTF-8, as
// on servers and CI runners) reports "c", and Intl throws a RangeError for it. Then the date uses the default locale
// instead of the Date button doing nothing.

export function todayText(date = new Date(), locale: string | undefined = globalThis.navigator?.language): string {
  return new Intl.DateTimeFormat(usableLocale(locale), { dateStyle: 'medium' }).format(date);
}

/** `locale` if Intl accepts it, else undefined (the default locale). */
function usableLocale(locale: string | undefined): string | undefined {
  if (!locale) return undefined;
  try {
    return Intl.getCanonicalLocales(locale)[0];
  } catch {
    return undefined;
  }
}
