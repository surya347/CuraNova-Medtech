/**
 * Runtime switches for the PSA delivery automation.
 * The bypass lets an admin silence the trigger handlers during a data load,
 * then recalculate once afterwards instead of firing logic record by record.
 */
public with sharing class PSA_Bypass {

    // Recursion guard: a rollup updates Project, which must not re-enter the handlers.
    public static Boolean inRollup = false;

    public static Boolean isOff() {
        PSA_Settings__c s = PSA_Settings__c.getInstance();
        return s != null && s.Bypass_Triggers__c == true;
    }

    public static Boolean shouldSkip() {
        return inRollup || isOff();
    }
}