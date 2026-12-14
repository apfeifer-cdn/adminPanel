import { LightningElement, wire } from 'lwc';
import getAuditLog from '@salesforce/apex/B2BAccountAdminController.getAuditLog';

export default class B2bAuditLog extends LightningElement {
    rows = [];
    error;

    @wire(getAuditLog)
    wired({ data, error }) {
        if (data) {
            this.rows = data.map(r => ({
                id: r.Id,
                name: r.Name,
                actor: r.Actor__r ? r.Actor__r.Name : '',
                targetContact: r.Target_Contact__r ? r.Target_Contact__r.Name : '',
                action: r.Action__c,
                details: r.Details__c,
                when: r.CreatedDate
            }));
        } else if (error) {
            this.error = (error.body && error.body.message) || error.message;
        }
    }
}
