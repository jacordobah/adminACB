package acbManagement.infra.configuration;

import com.zaxxer.hikari.HikariDataSource;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.datasource.LazyConnectionDataSourceProxy;
import org.springframework.jdbc.datasource.lookup.AbstractRoutingDataSource;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import javax.sql.DataSource;
import java.util.Map;

@Configuration
public class ReadRoutingDataSourceConfig {

    @Bean
    @Primary
    public DataSource dataSource(
            @Value("${SPRING_DATASOURCE_URL}") String writeUrl,
            @Value("${SPRING_DATASOURCE_READ_URL:}") String readUrl,
            @Value("${SPRING_DATASOURCE_USERNAME}") String username,
            @Value("${SPRING_DATASOURCE_PASSWORD}") String password,
            @Value("${spring.datasource.driver-class-name}") String driverClassName) {
        DataSource primary = pool(writeUrl, username, password, driverClassName);
        DataSource read = readUrl.isBlank()
                ? primary
                : pool(readUrl, username, password, driverClassName);

        AbstractRoutingDataSource routing = new AbstractRoutingDataSource() {
            @Override
            protected Object determineCurrentLookupKey() {
                return routingKey();
            }
        };
        routing.setTargetDataSources(Map.of("WRITE", primary, "READ", read));
        routing.setDefaultTargetDataSource(primary);
        routing.setLenientFallback(false);
        routing.afterPropertiesSet();
        return new LazyConnectionDataSourceProxy(routing);
    }

    static String routingKey() {
        return TransactionSynchronizationManager.isCurrentTransactionReadOnly()
                ? "READ" : "WRITE";
    }

    private static HikariDataSource pool(
            String url, String username, String password, String driverClassName) {
        HikariDataSource dataSource = new HikariDataSource();
        dataSource.setJdbcUrl(url);
        dataSource.setUsername(username);
        dataSource.setPassword(password);
        dataSource.setDriverClassName(driverClassName);
        return dataSource;
    }
}
