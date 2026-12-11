/**
 * The field names of the quiet bot check (lib/forms/bot.ts), kept apart
 * from it so a form in the browser can name them without pulling the
 * server's crypto into the page.
 */
export const HONEYPOT_FIELD = "website";
export const STAMP_FIELD = "served";
/** A token made when the form was served: the same form sent twice is one message (W7). */
export const ONCE_FIELD = "once";
