System.schedule(
    'Purge Historique VoltCare - Quotidienne',
    '0 0 2 * * ?',
    new PurgeHistorique()
);