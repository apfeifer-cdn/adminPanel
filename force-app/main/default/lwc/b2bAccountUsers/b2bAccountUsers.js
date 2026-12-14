import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { errorMessage } from 'c/b2bAdminUtils';
import listAccountUsers from '@salesforce/apex/B2BAccountAdminController.listAccountUsers';
import setContactFlag from '@salesforce/apex/B2BAccountAdminController.setContactFlag';
import setContactEmail from '@salesforce/apex/B2BAccountAdminController.setContactEmail';
import inviteExistingContact from '@salesforce/apex/B2BAccountAdminController.inviteExistingContact';
import cancelInvite from '@salesforce/apex/B2BAccountAdminController.cancelInvite';
import deactivateUser from '@salesforce/apex/B2BAccountAdminController.deactivateUser';
import reactivateUser from '@salesforce/apex/B2BAccountAdminController.reactivateUser';
import triggerPasswordReset from '@salesforce/apex/B2BAccountAdminController.triggerPasswordReset';

/**
 * Each toggle column maps to: the component property holding the Contact
 * field API name, the UserRow property it displays, the toggleKey the server
 * uses for the audit action, and the toast wording.
 */
const TOGGLES = {
    admin:     { prop: 'adminField',     row: 'isAccountAdmin',     on: 'Admin granted',               off: 'Admin revoked' },
    purchase:  { prop: 'purchaseField',  row: 'canPurchase',        on: 'Purchase granted',            off: 'Purchase revoked' },
    allOrders: { prop: 'allOrdersField', row: 'canViewAllOrders',   on: 'Can see all Account orders',  off: 'Restricted to own orders' },
    financial: { prop: 'financialField', row: 'hasFinancialAccess', on: 'Financial access granted',    off: 'Financial access revoked' }
};

export default class B2bAccountUsers extends LightningElement {
    // Contact field API names — configured per site in Experience Builder.
    @api adminField = 'Is_Account_Admin__c';
    @api purchaseField = 'Places_Orders_Caps_Direct__c';
    @api allOrdersField = 'Can_View_All_Orders__c';
    @api financialField = 'Is_Finance_User__c';
    // Per-site commerce status picklist and the values that mean
    // invited / not invited. Setting the approved value is what makes the
    // org's ContactTrigger provision the storefront user.
    @api statusField = 'Caps_Direct_Commerce_Status__c';
    @api approvedValue = 'Approved';
    @api revokedValue = '';
    // This site's DRI company (Contact.Associated_DRI_Companies__c): CDN or
    // DDT. Written by Add user and Invite. No default on purpose: a wrong
    // company is worse than the server's "not configured" error.
    @api driCompanyValue = '';
    // Financial access column. Off until the org's permission set sync for
    // Is_Finance_User__c is enabled, so admins don't flip a toggle that
    // does nothing yet.
    @api showFinancialAccess = false;
    // How many rows to show before the "Show more" button. Configured in
    // Experience Builder so big accounts don't get hundreds of rows at once.
    @api pageSize = 25;

    @track rows = [];
    @track visibleCount = 0;
    @track loading = false;
    @track showForm = false;
    @track errorMessage = '';
    // Inline success banner (LWR sites don't render toasts). Auto-clears.
    @track noticeMessage = '';
    noticeTimer = null;

    @track emailModalContactId = null;
    @track emailModalName = '';
    @track emailModalValue = '';
    @track emailModalSaving = false;

    connectedCallback() {
        this.load();
    }

    get fieldParams() {
        return {
            adminField: this.adminField,
            purchaseField: this.purchaseField,
            allOrdersField: this.allOrdersField,
            financialField: this.financialField,
            statusField: this.statusField,
            approvedValue: this.approvedValue,
            revokedValue: this.revokedValue
        };
    }

    get financialVisible() {
        return this.showFinancialAccess === true || this.showFinancialAccess === 'true';
    }

    get effectivePageSize() {
        const n = parseInt(this.pageSize, 10);
        return Number.isFinite(n) && n > 0 ? n : 25;
    }

    get visibleRows() {
        return this.rows.slice(0, this.visibleCount);
    }

    get hasMore() {
        return this.rows.length > this.visibleCount;
    }

    get remainingCount() {
        return Math.max(0, this.rows.length - this.visibleCount);
    }

    get showMoreLabel() {
        const next = Math.min(this.effectivePageSize, this.remainingCount);
        return `Show ${next} more`;
    }

    get countLabel() {
        return `Showing ${Math.min(this.visibleCount, this.rows.length)} of ${this.rows.length}`;
    }

    showMore() {
        this.visibleCount = Math.min(this.rows.length, this.visibleCount + this.effectivePageSize);
    }

    async load() {
        this.loading = true;
        try {
            const raw = await listAccountUsers(this.fieldParams);
            this.rows = (raw || []).map(r => this.decorateRow(r));
            // Keep whatever the admin has already expanded to across reloads,
            // but never show fewer than one page.
            this.visibleCount = Math.max(this.visibleCount, this.effectivePageSize);
            this.errorMessage = '';
        } catch (e) {
            this.errorMessage = this.msg(e);
            this.rows = [];
        } finally {
            this.loading = false;
        }
    }

    decorateRow(r) {
        const hasUser        = !!r.hasUser;
        const isActive       = !!r.isActive;
        const isInvited      = !!r.isInvited;
        const isInactiveUser = hasUser && !isActive;
        const invitePending  = !hasUser && isInvited;
        const needsInvite    = !hasUser && !isInvited;
        const hasEmail       = !!(r.email && r.email.trim());
        const isSelf         = !!r.isCurrentUser;
        let statusLabel;
        if (isActive) statusLabel = 'Active';
        else if (isInactiveUser) statusLabel = 'Inactive';
        else if (invitePending) statusLabel = 'Invite pending';
        else statusLabel = 'Not invited';
        return {
            ...r,
            statusLabel,
            isInactiveUser,
            invitePending,
            needsInvite,
            hasEmail,
            isSelf,
            // Hide actions that aren't valid against your own User: password
            // reset (Salesforce blocks self-reset via Apex) and deactivate
            // (would lock yourself out).
            showSelfRestrictedActions: isActive && !isSelf,
            inviteDisabled: !hasEmail,
            // Permission toggles are only live for Active users. Rows that
            // are inactive, invite-pending, or not invited still show the
            // stored value but greyed out — set them in the Add user form or
            // once the user is active.
            togglesDisabled: !isActive,
            // Additionally, don't let an admin remove their own admin flag —
            // it's the field that gates their access to this component.
            adminToggleDisabled: !isActive || isSelf,
            rowClass: (isActive || !hasUser) ? '' : 'slds-text-color_weak'
        };
    }

    /**
     * Apply a partial change to a row in this.rows and return the previous
     * snapshot (used to revert on server failure).
     */
    patchRow(contactId, patch) {
        let prev = null;
        this.rows = this.rows.map(r => {
            if (r.contactId === contactId) {
                prev = r;
                return this.decorateRow({ ...r, ...patch });
            }
            return r;
        });
        return prev;
    }

    revert(prev) {
        if (!prev) return;
        this.rows = this.rows.map(r => (r.contactId === prev.contactId ? prev : r));
    }

    openForm() { this.showForm = true; this.errorMessage = ''; }
    closeForm() { this.showForm = false; }

    async onContactCreated() {
        this.showForm = false;
        this.toast('User added', 'The contact has been approved for this store; their login is being created.', 'success');
        await this.load();
    }

    // ---------- toggle handler (optimistic) ----------

    async handleToggle(event) {
        const el = event.currentTarget;
        const contactId = el.dataset.contactid;
        const key = el.dataset.key;
        const value = el.checked;
        const t = TOGGLES[key];
        if (!t) return;

        const prev = this.patchRow(contactId, { [t.row]: value });
        try {
            await setContactFlag({
                targetContactId: contactId,
                fieldApiName: this[t.prop],
                value,
                toggleKey: key
            });
            this.toast('Success', value ? t.on : t.off, 'success');
        } catch (e) {
            this.revert(prev);
            this.showError(e);
        }
    }

    showError(e) {
        const message = this.msg(e);
        this.errorMessage = message;
        this.noticeMessage = '';
        this.toast('Error', message, 'error');
    }

    // ---------- button handlers (full reload) ----------

    async handleInvite(event) {
        const contactId = event.currentTarget.dataset.contactid;
        await this.run(
            () => inviteExistingContact({
                targetContactId: contactId,
                ...this.fieldParams,
                driCompanyValue: this.driCompanyValue
            }),
            'Invite queued'
        );
    }

    async handleCancelInvite(event) {
        const contactId = event.currentTarget.dataset.contactid;
        await this.run(
            () => cancelInvite({ targetContactId: contactId, ...this.fieldParams }),
            'Invite cancelled'
        );
    }

    async handleDeactivate(event) {
        const userId = event.currentTarget.dataset.userid;
        await this.run(
            () => deactivateUser({ targetUserId: userId, ...this.fieldParams }),
            'User deactivated'
        );
    }

    async handleReactivate(event) {
        const userId = event.currentTarget.dataset.userid;
        await this.run(
            () => reactivateUser({ targetUserId: userId, ...this.fieldParams }),
            'User reactivated'
        );
    }

    async handleResetPassword(event) {
        const userId = event.currentTarget.dataset.userid;
        await this.run(() => triggerPasswordReset({ targetUserId: userId }), 'Password reset email sent');
    }

    async run(action, successMsg) {
        this.loading = true;
        this.errorMessage = '';
        try {
            await action();
            this.toast('Success', successMsg, 'success');
        } catch (e) {
            this.showError(e);
        } finally {
            await this.load();
        }
    }

    // ---------- add email modal ----------

    startAddEmail(event) {
        const contactId = event.currentTarget.dataset.contactid;
        const row = this.rows.find(r => r.contactId === contactId);
        if (!row) return;
        this.emailModalContactId = contactId;
        this.emailModalName = `${row.firstName || ''} ${row.lastName || ''}`.trim();
        this.emailModalValue = '';
    }

    handleEmailModalInput(event) {
        this.emailModalValue = event.target.value;
    }

    cancelEmailModal() {
        this.emailModalContactId = null;
        this.emailModalValue = '';
    }

    async submitEmailModal() {
        if (!this.emailModalValue) return;
        this.emailModalSaving = true;
        try {
            await setContactEmail({
                targetContactId: this.emailModalContactId,
                email: this.emailModalValue
            });
            this.toast('Email saved', 'Saved to the contact record.', 'success');
            this.emailModalContactId = null;
            this.emailModalValue = '';
            await this.load();
        } catch (e) {
            this.showError(e);
        } finally {
            this.emailModalSaving = false;
        }
    }

    // ---------- utils ----------

    /**
     * Feedback goes inline first (the only thing LWR sites render) and also
     * as a toast for Lightning Experience / Aura pages.
     */
    toast(title, message, variant) {
        if (variant === 'success') {
            this.notice(message || title);
        }
        try {
            this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
        } catch (ignored) {
            // Toasts are unsupported on some surfaces; the inline banner covers it.
        }
    }

    notice(message) {
        this.noticeMessage = message;
        if (this.noticeTimer) {
            clearTimeout(this.noticeTimer);
        }
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.noticeTimer = setTimeout(() => { this.noticeMessage = ''; }, 4000);
    }

    disconnectedCallback() {
        if (this.noticeTimer) {
            clearTimeout(this.noticeTimer);
        }
    }

    msg(e) {
        return errorMessage(e);
    }
}
