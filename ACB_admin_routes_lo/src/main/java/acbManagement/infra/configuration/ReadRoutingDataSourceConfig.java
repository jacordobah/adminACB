package acbManagement.infra.configuration;

import com.zaxxer.hikari.HikariDataSource;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Primary;
import org.springframework.core.env.Environment;
import org.springframework.jdbc.datasource.lookup.AbstractRoutingDataSource;
import org.springframework.jdbc.datasource.LazyConnectionDataSourceProxy;
import org.springframework.transaction.support.TransactionSynchronizationManager;

import javax.sql.DataSource;
import java.util.HashMap;
import java.util.Map;

@Configuration(proxyBeanMethods = false)
public class ReadRoutingDataSourceConfig {

    @Bean
    @Primary
    public DataSource dataSource(Environment environment) {
        String writeUrl = first(environment,
                "SPRING_DATASOURCE_URL", "spring.datasource.url");
        String readUrl = first(environment,
                "SPRING_DATASOURCE_READ_URL", "spring.datasource.read-url");
        if (readUrl == null || readUrl.isBlank()) {
            readUrl = writeUrl;
        }
        String username = first(environment,
                "SPRING_DATASOURCE_USERNAME", "spring.datasource.username");
        String password = first(environment,
                "SPRING_DATASOURCE_PASSWORD", "spring.datasource.password");
        String driver = first(environment,
                "SPRING_DATASOURCE_DRIVER_CLASS_NAME", "spring.datasource.driver-class-name");
        if (driver == null || driver.isBlank()) {
            driver = "com.mysql.cj.jdbc.Driver";
        }

        HikariDataSource write = create(writeUrl, username, password, driver);
        HikariDataSource read = writeUrl.equals(readUrl)
                ? write
                : create(readUrl, username, password, driver);

        RoutingDataSource routing = new RoutingDataSource();
        Map<Object, Object> targets = new HashMap<>();
        targets.put("WRITE", write);
        targets.put("READ", read);
        routing.setTargetDataSources(targets);
        routing.setDefaultTargetDataSource(write);
        routing.afterPropertiesSet();

        return new LazyConnectionDataSourceProxy(routing);
    }

    private static HikariDataSource create(String url, String username, String password, String driver) {
        HikariDataSource dataSource = new HikariDataSource();
        dataSource.setJdbcUrl(url);
        dataSource.setUsername(username);
        dataSource.setPassword(password);
        dataSource.setDriverClassName(driver);
        return dataSource;
    }

    private static String first(Environment environment, String... names) {
        for (String name : names) {
            String value = environment.getProperty(name);
            if (value != null && !value.isBlank()) {
                return value;
            }
        }
        return null;
    }

    public static String resolveReadUrl(Environment environment) {
        String readUrl = first(environment,
                "SPRING_DATASOURCE_READ_URL", "spring.datasource.read-url");
        return readUrl == null || readUrl.isBlank()
                ? first(environment, "SPRING_DATASOURCE_URL", "spring.datasource.url")
                : readUrl;
    }

    static class RoutingDataSource extends AbstractRoutingDataSource {
        @Override
        public Object determineCurrentLookupKey() {
            return TransactionSynchronizationManager.isCurrentTransactionReadOnly()
                    ? "READ" : "WRITE";
        }
    }
}
