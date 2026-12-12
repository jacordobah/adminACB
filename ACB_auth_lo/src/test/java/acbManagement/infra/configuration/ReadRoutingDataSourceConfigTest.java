package acbManagement.infra.configuration;

import org.junit.jupiter.api.Test;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import java.lang.reflect.Method;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

class ReadRoutingDataSourceConfigTest {

    @Test
    void readUrlFallsBackToWriteUrl() {
        MockEnvironment environment = new MockEnvironment()
                .withProperty("SPRING_DATASOURCE_URL", "jdbc:mysql://write:3306/auth");
        assertEquals("jdbc:mysql://write:3306/auth",
                ReadRoutingDataSourceConfig.resolveReadUrl(environment));
    }

    @Test
    void readUrlUsesOptionalReadUrl() {
        MockEnvironment environment = new MockEnvironment()
                .withProperty("SPRING_DATASOURCE_URL", "jdbc:mysql://write:3306/auth")
                .withProperty("SPRING_DATASOURCE_READ_URL", "jdbc:mysql://acb_mysql_db:3307/auth");
        assertEquals("jdbc:mysql://acb_mysql_db:3307/auth",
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

    @Test
    void authenticationQueriesRemainOnThePrimary() throws NoSuchMethodException {
        Method login = acbManagement.service.AuthService.class
                .getMethod("login", acbManagement.dto.LoginRequest.class);
        Method loadUser = acbManagement.service.GuideDetailsService.class
                .getMethod("loadUserByUsername", String.class);

        assertFalse(login.getAnnotation(Transactional.class).readOnly());
        assertFalse(loadUser.getAnnotation(Transactional.class).readOnly());
    }
}
