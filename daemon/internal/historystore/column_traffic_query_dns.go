package historystore

import (
	"database/sql/driver"
	"fmt"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/sqlitedriver"
)

func init() {
	sqlitedriver.MustRegisterDeterministicScalarFunction("pax_dns_group", 3, func(a []driver.Value) (driver.Value, error) {
		v := make([]string, 3)
		for i := range a {
			if a[i] != nil {
				v[i] = fmt.Sprint(a[i])
			}
		}
		return config.TrafficDNSGroupID(v[0], v[1], v[2]), nil
	})
}
