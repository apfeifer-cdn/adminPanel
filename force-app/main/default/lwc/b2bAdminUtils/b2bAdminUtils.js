/**
 * Shared helpers for the B2B Account Admin components.
 *
 * Experience Cloud LWR sites do not render lightning/platformShowToastEvent,
 * so every component shows its feedback inline and only fires a toast as a
 * bonus for Aura / Lightning Experience pages.
 */

/**
 * Pull a human-readable message out of whatever an Apex call rejected with.
 * Shapes seen in the wild:
 *   { body: { message } }                     Aura / LEX
 *   { body: { error: [ { message } ] } }      LWR
 *   { body: [ { message } ] }                 LWR (some releases)
 *   { body: { pageErrors: [ { message } ] } } DML errors
 *   { message }                               plain Error
 *   'string'
 */
export function errorMessage(e) {
    if (!e) return 'Unexpected error';
    if (typeof e === 'string') return e;
    const body = e.body;
    if (body) {
        if (typeof body === 'string') return body;
        if (Array.isArray(body) && body.length && body[0].message) return body[0].message;
        if (body.message) return body.message;
        if (Array.isArray(body.error) && body.error.length && body.error[0].message) return body.error[0].message;
        if (Array.isArray(body.pageErrors) && body.pageErrors.length && body.pageErrors[0].message) return body.pageErrors[0].message;
        if (body.output && Array.isArray(body.output.errors) && body.output.errors.length && body.output.errors[0].message) {
            return body.output.errors[0].message;
        }
    }
    if (Array.isArray(e.error) && e.error.length && e.error[0].message) return e.error[0].message;
    if (e.message) return e.message;
    return 'Unexpected error';
}
