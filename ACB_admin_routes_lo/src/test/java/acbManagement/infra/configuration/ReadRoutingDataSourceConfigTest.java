package acbManagement.infra.configuration;

import org.junit.jupiter.api.Test;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import static org.junit.jupiter.api.Assertions.assertEquals;

class ReadRoutingDataSourceConfigTest {

    @Test
    void readUrlFallsBackToWriteUrl() {
        MockEnvironment environment = new MockEnvironment()
                .withProperty("SPRING_DATASOURCE_URL", "jdbc:mysql://write:3306/routes");
        assertEquals("jdbc:mysql://write:3306/routes",
                ReadRoutingDataSourceConfig.resolveReadUrl(environment));
    }

    @Test
    void readUrlUsesOptionalReadUrl() {
        MockEnvironment environment = new MockEnvironment()
                .withProperty("SPRING_DATASOURCE_URL", "jdbc:mysql://write:3306/routes")
                .withProperty("SPRING_DATASOURCE_READ_URL", "jdbc:mysql://acb_mysql_db:3307/routes");
        assertEquals("jdbc:mysql://acb_mysql_db:3307/routes",
                ReadRoutingDataSourceConfig.resolveReadUrl(environment));
    }

    @Test
    void routingKeyFollowsReadOnlyTransaction() {
        ReadRoutingDataSourceConfig.RoutingDataSource routing =
                new ReadRoutingDataSourceConfig.RoutingDataSource();
        TransactionSynchronizationManager.setCurrentTransactionReadOnly(false);
        assertEquals("WRITE", routing.determineCurrentLookupKey());
        TransactionSynchronizationManager.setCurrentTransactionReadOnly(true);
        assertEquals("READ", routing.determineCurrentLookupKey());
        TransactionSynchronizationManager.clear();
    }
}
