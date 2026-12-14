/**
 * Shared fixtures for B2B Account Admin tests.
 *
 * Tests need a User linked to a Contact (a "community buyer"). We look up any
 * portal-style Profile the org has (the actual name varies by sandbox), and
 * gracefully skip setup when no such Profile exists.
 *
 * The panel's Contact field names are configured in Experience Builder, so
 * tests resolve each slot to a field that is guaranteed to exist (in this repo
 * or as a standard field) when the org doesn't have the per-site defaults
 * (Places_Orders_Caps_Direct__c / Caps_Direct_Commerce_Status__c).
 */
@IsTest
public class B2BAccountAdminTestUtils {

    public static final String PERMSET_ACCOUNT_ADMIN = 'B2B_Account_Admin';

    /** Field config for tests: defaults where the org has them, repo/standard fields otherwise. */
    public static B2BAccountAdminService.FieldConfig config() {
        B2BAccountAdminService.FieldConfig cfg = new B2BAccountAdminService.FieldConfig();
        cfg.adminField     = 'Is_Account_Admin__c';
        cfg.purchaseField  = fieldOrFallback('Places_Orders_Caps_Direct__c', 'Can_View_All_Orders__c');
        cfg.allOrdersField = 'Can_View_All_Orders__c';
        cfg.financialField = 'Is_Finance_User__c';

        // Commerce status: tests deliberately use a standard Contact picklist
        // that no org automation watches, never the real per-site approval
        // field. Writing Approved to Caps_Direct_Commerce_Status__c fires the
        // org's approval flow and user-creation handler, which fault under
        // bare test data. The panel's own logic (a picklist written in its
        // own DML, read back as invited / not invited) is exercised just the
        // same. The candidate must be readable and editable by the running
        // user: Lead Source, for example, is hidden by FLS in some orgs.
        String statusField = pickStatusField();
        List<String> values = statusField == null ? new List<String>() : activePicklistValues(statusField);
        cfg.statusField   = statusField;
        cfg.approvedValue = values.isEmpty() ? null : values[0];
        cfg.revokedValue  = null;
        return cfg;
    }

    /** First standard picklist the running user can read and write, with at least one active value. */
    public static String pickStatusField() {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
        for (String candidate : new List<String>{ 'Salutation', 'LeadSource' }) {
            Schema.SObjectField f = fields.get(candidate.toLowerCase());
            if (f == null) continue;
            Schema.DescribeFieldResult d = f.getDescribe();
            if (d.getType() == Schema.DisplayType.PICKLIST && d.isAccessible() && d.isUpdateable()
                && !activePicklistValues(candidate).isEmpty()) {
                return d.getName();
            }
        }
        return null;
    }

    public static List<String> activePicklistValues(String field) {
        List<String> out = new List<String>();
        Schema.SObjectField f = Schema.SObjectType.Contact.fields.getMap().get(field.toLowerCase());
        if (f == null) return out;
        for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
            if (e.isActive()) out.add(e.getValue());
        }
        return out;
    }

    /** True when the test config resolved to a usable status picklist and value. */
    public static Boolean hasStatusConfig() {
        B2BAccountAdminService.FieldConfig cfg = config();
        return cfg.statusField != null && cfg.approvedValue != null;
    }

    /** Insert that bypasses blocking duplicate rules, for fixtures that need a duplicate on purpose. */
    public static void insertAllowingDuplicates(SObject record) {
        Database.DMLOptions dml = new Database.DMLOptions();
        dml.DuplicateRuleHeader.allowSave = true;
        dml.DuplicateRuleHeader.runAsCurrentUser = true;
        Database.SaveResult r = Database.insert(record, dml);
        if (!r.isSuccess()) {
            throw new DmlException(r.getErrors()[0].getMessage());
        }
    }

    public static String fieldOrFallback(String preferred, String fallback) {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
        return fields.containsKey(preferred.toLowerCase()) ? preferred : fallback;
    }

    public static Boolean isApproved(Id contactId, B2BAccountAdminService.FieldConfig cfg) {
        Contact c = Database.query('SELECT ' + cfg.statusField + ' FROM Contact WHERE Id = :contactId LIMIT 1');
        String v = (String) c.get(cfg.statusField);
        return v != null && v == cfg.approvedValue;
    }

    public static void approve(Id contactId, B2BAccountAdminService.FieldConfig cfg) {
        Contact c = new Contact(Id = contactId);
        c.put(cfg.statusField, cfg.approvedValue);
        update c;
    }

    /**
     * The service checks FLS via describe before writing a configured field.
     * Tests that run in system context (no runAs) skip when the running user
     * lacks edit access to the repo's Contact fields.
     */
    public static Boolean canEditPanelFields() {
        return Schema.SObjectType.Contact.fields.Is_Account_Admin__c.isUpdateable()
            && Schema.SObjectType.Contact.fields.Can_View_All_Orders__c.isUpdateable()
            && Schema.SObjectType.Contact.fields.Is_Finance_User__c.isUpdateable()
            && hasStatusConfig();
    }

    public static Boolean flag(Id contactId, String field) {
        Contact c = Database.query('SELECT ' + field + ' FROM Contact WHERE Id = :contactId LIMIT 1');
        return (Boolean) c.get(field) == true;
    }

    public static Profile findCommunityProfile() {
        List<Profile> ps = [
            SELECT Id, Name, UserType FROM Profile
            WHERE UserType IN ('CspLitePortal','PowerCustomerSuccess','PowerPartner','CustomerSuccess')
            LIMIT 1
        ];
        return ps.isEmpty() ? null : ps[0];
    }

    public static Account newAccount(String name) {
        Account a = new Account(Name = name);
        insert a;
        return a;
    }

    public static Contact newContact(Id accountId, String firstName, String lastName, Boolean isAdmin) {
        Contact c = new Contact(
            AccountId = accountId,
            FirstName = firstName,
            LastName  = lastName,
            Email     = (firstName + '.' + lastName + '@example.invalid').toLowerCase(),
            Is_Account_Admin__c = isAdmin
        );
        insert c;
        return c;
    }

    /**
     * Returns a User linked to the given contact, or null when the org isn't
     * configured to let Apex create community users (no community profile,
     * or the "Allow using standard external profiles for self-registration,
     * user creation and login" Digital Experiences setting is off).
     * Callers should skip the rest of the test when this returns null so the
     * suite stays portable across orgs.
     */
    public static User newCommunityUser(Id contactId, String uniqSuffix) {
        Profile p = findCommunityProfile();
        if (p == null) {
            return null;
        }
        Contact c = [SELECT FirstName, LastName, Email FROM Contact WHERE Id = :contactId LIMIT 1];
        User u = new User(
            ContactId         = contactId,
            ProfileId         = p.Id,
            FirstName         = c.FirstName,
            LastName          = c.LastName,
            Email             = c.Email,
            Username          = c.Email + '.' + uniqSuffix + '.b2btest',
            Alias             = (c.FirstName == null ? 't' : c.FirstName.left(1)) + c.LastName.left(4),
            CommunityNickname = 'nick' + uniqSuffix,
            TimeZoneSidKey    = 'America/Los_Angeles',
            LocaleSidKey      = 'en_US',
            EmailEncodingKey  = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            IsActive          = true
        );
        try {
            insert u;
            return u;
        } catch (DmlException e) {
            // Common when the org hasn't enabled "Allow using standard
            // external profiles for self-registration, user creation and
            // login" under Digital Experiences > Settings. Treat as a soft
            // skip so tests pass regardless of org config.
            System.debug(LoggingLevel.WARN,
                'Skipping community user creation in test: ' + e.getMessage());
            return null;
        }
    }

    public static void assignPermSet(Id userId, String apiName) {
        List<PermissionSet> sets = [SELECT Id FROM PermissionSet WHERE Name = :apiName LIMIT 1];
        if (sets.isEmpty()) return;
        insert new PermissionSetAssignment(
            AssigneeId = userId, PermissionSetId = sets[0].Id
        );
    }
}
