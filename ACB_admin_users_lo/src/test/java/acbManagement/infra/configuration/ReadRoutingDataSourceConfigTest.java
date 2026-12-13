package acbManagement.infra.configuration;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import static org.junit.jupiter.api.Assertions.assertEquals;

class ReadRoutingDataSourceConfigTest {

    @AfterEach
    void clearTransactionState() {
        TransactionSynchronizationManager.clear();
    }

    @Test
    void routesReadOnlyTransactionsToReadDataSource() {
        TransactionSynchronizationManager.setCurrentTransactionReadOnly(true);

        assertEquals("READ", ReadRoutingDataSourceConfig.routingKey());
    }

    @Test
    void routesNormalTransactionsToWriteDataSource() {
        TransactionSynchronizationManager.setCurrentTransactionReadOnly(false);

        assertEquals("WRITE", ReadRoutingDataSourceConfig.routingKey());
    }
}
