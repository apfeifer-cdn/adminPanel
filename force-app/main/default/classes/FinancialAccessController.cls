/**
 * Backs the Admin Panel's per-user "Financial Access" toggle. Lets an Account
 * Admin grant or revoke Is_Finance_User__c on the individual users in their
 * own account.
 *
 * The security boundary is an explicit authorization check (the running user is
 * an Account Admin and the target contact belongs to the same account), not
 * record sharing or FLS — the member read/write runs in a nested
 * `without sharing` class so an admin can manage members they may not otherwise
 * have direct access to.
 */
public with sharing class FinancialAccessController {
    @AuraEnabled(cacheable=true)
    public static List<MemberView> getAccountMembers() {
        Contact admin = resolveAdminContact();
        if (admin == null || admin.Is_Account_Admin__c != true || admin.AccountId == null) {
            return new List<MemberView>();
        }
        return membersForAccount(admin.AccountId);
    }

    @AuraEnabled
    public static void setFinancialAccess(Id contactId, Boolean granted) {
        Contact admin = resolveAdminContact();
        Boolean isAdmin = admin != null && admin.Is_Account_Admin__c == true;
        Id adminAccountId = admin == null ? null : admin.AccountId;
        Id targetAccountId = new MemberReader().accountForContact(contactId);

        if (!authorize(isAdmin, adminAccountId, targetAccountId)) {
            throw new AuraHandledException(
                'You are not authorized to manage financial access for this user.'
            );
        }
        applyAccess(contactId, granted == true);
    }

    private static Contact resolveAdminContact() {
        List<User> users = [
            SELECT Contact.AccountId, Contact.Is_Account_Admin__c
            FROM User
            WHERE Id = :UserInfo.getUserId()
            WITH SECURITY_ENFORCED
            LIMIT 1
        ];
        return (users.isEmpty() || users[0].Contact == null) ? null : users[0].Contact;
    }

    /**
     * Pure authorization rule: the running user must be an Account Admin and the
     * target contact must belong to the admin's own account.
     */
    @TestVisible
    private static Boolean authorize(Boolean isAdmin, Id adminAccountId, Id targetAccountId) {
        return isAdmin == true && adminAccountId != null && adminAccountId == targetAccountId;
    }

    @TestVisible
    private static List<MemberView> membersForAccount(Id accountId) {
        return new MemberReader().listMembers(accountId);
    }

    @TestVisible
    private static void applyAccess(Id contactId, Boolean granted) {
        new MemberReader().updateAccess(contactId, granted);
    }

    without sharing class MemberReader {
        List<MemberView> listMembers(Id accountId) {
            List<MemberView> members = new List<MemberView>();
            for (Contact c : [
                SELECT Id, Name, Is_Account_Admin__c, Is_Finance_User__c
                FROM Contact
                WHERE AccountId = :accountId
                ORDER BY Name
            ]) {
                MemberView m = new MemberView();
                m.contactId = c.Id;
                m.name = c.Name;
                m.isAdmin = c.Is_Account_Admin__c == true;
                m.canViewFinancials = c.Is_Finance_User__c == true;
                members.add(m);
            }
            return members;
        }

        Id accountForContact(Id contactId) {
            List<Contact> cs = [SELECT AccountId FROM Contact WHERE Id = :contactId LIMIT 1];
            return cs.isEmpty() ? null : cs[0].AccountId;
        }

        void updateAccess(Id contactId, Boolean granted) {
            update new Contact(Id = contactId, Is_Finance_User__c = granted);
        }
    }

    public class MemberView {
        @AuraEnabled public Id contactId;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean isAdmin;
        @AuraEnabled public Boolean canViewFinancials;
    }
}
