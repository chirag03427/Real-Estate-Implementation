public class CommissionSplitTriggerHandler {

    public static void onAfterInsertOrUpdate(List<Commission_Split__c> splits) {
        validateSplitTotals(splits);
    }

    private static void validateSplitTotals(List<Commission_Split__c> splits) {
        // Collect all Commission IDs from the splits being saved
        Set<Id> commissionIds = new Set<Id>();
        for (Commission_Split__c split : splits) {
            if (split.Commission__c != null) commissionIds.add(split.Commission__c);
        }
        if (commissionIds.isEmpty()) return;

        // Aggregate total Split_Pct__c per Commission
        List<AggregateResult> results = [
            SELECT Commission__c commId, SUM(Split_Pct__c) totalPct
            FROM Commission_Split__c
            WHERE Commission__c IN :commissionIds
            GROUP BY Commission__c
        ];

        // Check each commission total
        Map<Id, Decimal> commTotals = new Map<Id, Decimal>();
        for (AggregateResult ar : results) {
            commTotals.put((Id) ar.get('commId'), (Decimal) ar.get('totalPct'));
        }

        // Add errors to splits that belong to commissions with wrong totals
        for (Commission_Split__c split : splits) {
            if (split.Commission__c == null) continue;

            Decimal total = commTotals.containsKey(split.Commission__c)
                ? commTotals.get(split.Commission__c) : 0;

            // Allow small floating point rounding (99.99 to 100.01 accepted)
            if (total < 99.99 || total > 100.01) {
                split.addError(
                    'Commission splits must total exactly 100%. '
                    + 'Current total for this commission: '
                    + total.setScale(2) + '%. '
                    + 'Please adjust split percentages before saving.'
                );
            }
        }
    }
}