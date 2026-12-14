import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { errorMessage } from 'c/b2bAdminUtils';
import createContact from '@salesforce/apex/B2BAccountAdminController.createContact';

/**
 * "Add user" modal. Creates (or reuses) a Contact on the admin's Account with
 * the entered name and email, approves it for this store (which makes the
 * org's ContactTrigger provision the storefront user), and writes the
 * Can purchase / See all orders flags. Admin and Financial access are not
 * offered here: their permission sets are assigned by automation that only
 * acts on Contacts that already have a User, so they are granted from the
 * row once the user is Active (the server enforces this too).
 */
export default class B2bAccountUserForm extends LightningElement {
    // Contact checkbox API names, passed down from b2bAccountUsers.
    @api adminField;
    @api purchaseField;
    @api allOrdersField;
    @api financialField;
    @api statusField;
    @api approvedValue;
    @api revokedValue;
    @api driCompanyValue;
    @api showFinancialAccess = false;

    @track firstName = '';
    @track lastName = '';
    @track email = '';
    @track grantPurchase = false;
    @track grantAllOrders = false;
    @track submitting = false;
    // Shown inline in the modal. LWR sites don't render toasts.
    @track errorMessage = '';

    handleFirstName(event) {
        this.firstName = event.target.value;
    }
    handleLastName(event) {
        this.lastName = event.target.value;
    }
    handleEmail(event) {
        this.email = event.target.value;
    }
    handleGrantPurchase(event) {
        this.grantPurchase = event.target.checked;
    }
    handleGrantAllOrders(event) {
        this.grantAllOrders = event.target.checked;
    }

    cancel() {
        this.dispatchEvent(new CustomEvent('cancel'));
    }

    async submit() {
        if (!this.firstName || !this.lastName || !this.email) {
            this.errorMessage = 'First name, last name, and email are required.';
            this.toast('Missing fields', this.errorMessage, 'warning');
            return;
        }
        this.errorMessage = '';
        this.submitting = true;
        try {
            await createContact({
                firstName: this.firstName,
                lastName: this.lastName,
                email: this.email,
                adminField: this.adminField,
                purchaseField: this.purchaseField,
                allOrdersField: this.allOrdersField,
                financialField: this.financialField,
                statusField: this.statusField,
                approvedValue: this.approvedValue,
                revokedValue: this.revokedValue,
                grantAdmin: null,        // granted from the row once Active
                grantPurchase: this.grantPurchase,
                grantAllOrders: this.grantAllOrders,
                grantFinancial: null,    // granted from the row once Active
                driCompanyValue: this.driCompanyValue
            });
            this.dispatchEvent(new CustomEvent('created'));
        } catch (e) {
            this.errorMessage = errorMessage(e);
            this.toast('Error adding user', this.errorMessage, 'error');
        } finally {
            this.submitting = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
