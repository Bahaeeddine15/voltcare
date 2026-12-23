/**
 * VC-88 — Journal centralise des integrations VoltCare.
 * Utilisable par la passerelle, l'API IA, Telegram, Agentforce et Stripe.
 */
public without sharing class JournalIntegration {

    /**
     * Prepare une entree de journal sans faire de DML.
     */
    public static Integration_Log__c creer(
        String source,
        String niveau,
        String message,
        String contenu,
        String codeBorne,
        String typeEvenement,
        Integer codeHttp
    ) {
        return new Integration_Log__c(
            Source__c = source,
            Niveau__c = niveau,
            Message__c = limiter(
                String.isBlank(message) ? 'Message non renseigne' : message,
                5000
            ),
            Contenu__c = limiter(contenu, 32768),
            Code_Borne__c = limiter(codeBorne, 20),
            Type_Evenement__c = limiter(typeEvenement, 30),
            Code_HTTP__c = codeHttp
        );
    }

    /**
     * Enregistre les journaux en une seule operation DML.
     * Un enregistrement invalide ne bloque pas les autres.
     */
    public static void enregistrer(
        List<Integration_Log__c> journaux
    ) {
        if (journaux == null || journaux.isEmpty()) {
            return;
        }

        // Mode système : le journal doit s'écrire même quand l'utilisateur connecté
        // (technicien, client du portail) n'a aucun droit sur Integration_Log__c.
        Database.insert(journaux, false, AccessLevel.SYSTEM_MODE);
    }

    private static String limiter(String valeur, Integer longueur) {
        if (valeur == null || valeur.length() <= longueur) {
            return valeur;
        }

        return valeur.substring(0, longueur);
    }
}