package cfoptimizer

import (
	"bytes"
	"strings"
	"time"
)

type coloInfo struct {
	CountryCode string
	Country     string
	City        string
}

// LookupColo resolves a Cloudflare 3-letter IATA airport code in O(1) memory time.
// Unknown future IATA codes still succeed with the raw code so edge telemetry never fails.
func LookupColo(code string, at time.Time) (Location, bool) {
	code = strings.ToUpper(strings.TrimSpace(code))
	if len(code) != 3 {
		return Location{}, false
	}
	if at.IsZero() {
		at = time.Now()
	}
	if info, ok := cfColoTable[code]; ok {
		return Location{
			CountryCode: info.CountryCode,
			Country:     info.Country,
			City:        info.City + " (" + code + ")",
			Source:      "cf-colo:" + code,
			At:          at,
		}, true
	}
	return Location{
		City:   code,
		Source: "cf-colo:" + code,
		At:     at,
	}, true
}

// ParseTrace extracts the Cloudflare edge IATA colo and client loc from /cdn-cgi/trace.
func ParseTrace(body []byte, at time.Time) (string, Location, bool) {
	var colo string
	for _, line := range bytes.Split(body, []byte{'\n'}) {
		if bytes.HasPrefix(line, []byte("colo=")) {
			colo = strings.TrimSpace(string(line[5:]))
			break
		}
	}
	if colo == "" {
		return "", Location{}, false
	}
	loc, ok := LookupColo(colo, at)
	return colo, loc, ok
}

// cfColoTable covers global Cloudflare edge datacenters by IATA airport code.
var cfColoTable = map[string]coloInfo{
	// Greater China & East Asia
	"HKG": {"HK", "Hong Kong", "Hong Kong"},
	"MFM": {"MO", "Macau", "Macau"},
	"TPE": {"TW", "Taiwan", "Taipei"},
	"KHH": {"TW", "Taiwan", "Kaohsiung"},
	"NRT": {"JP", "Japan", "Tokyo"},
	"HND": {"JP", "Japan", "Tokyo"},
	"KIX": {"JP", "Japan", "Osaka"},
	"FUK": {"JP", "Japan", "Fukuoka"},
	"OKA": {"JP", "Japan", "Naha"},
	"ICN": {"KR", "South Korea", "Seoul"},
	"GMP": {"KR", "South Korea", "Seoul"},
	"PUS": {"KR", "South Korea", "Busan"},
	"ULN": {"MN", "Mongolia", "Ulaanbaatar"},
	// Southeast & South Asia
	"SIN": {"SG", "Singapore", "Singapore"},
	"KUL": {"MY", "Malaysia", "Kuala Lumpur"},
	"JHB": {"MY", "Malaysia", "Johor Bahru"},
	"KCH": {"MY", "Malaysia", "Kuching"},
	"BKK": {"TH", "Thailand", "Bangkok"},
	"CNX": {"TH", "Thailand", "Chiang Mai"},
	"SGN": {"VN", "Vietnam", "Ho Chi Minh City"},
	"HAN": {"VN", "Vietnam", "Hanoi"},
	"DAD": {"VN", "Vietnam", "Da Nang"},
	"MNL": {"PH", "Philippines", "Manila"},
	"CEB": {"PH", "Philippines", "Cebu"},
	"CGK": {"ID", "Indonesia", "Jakarta"},
	"DPS": {"ID", "Indonesia", "Denpasar"},
	"PNH": {"KH", "Cambodia", "Phnom Penh"},
	"VTE": {"LA", "Laos", "Vientiane"},
	"RGN": {"MM", "Myanmar", "Yangon"},
	"BWN": {"BN", "Brunei", "Bandar Seri Begawan"},
	"BOM": {"IN", "India", "Mumbai"},
	"DEL": {"IN", "India", "New Delhi"},
	"BLR": {"IN", "India", "Bengaluru"},
	"MAA": {"IN", "India", "Chennai"},
	"HYD": {"IN", "India", "Hyderabad"},
	"CCU": {"IN", "India", "Kolkata"},
	"AMD": {"IN", "India", "Ahmedabad"},
	"COK": {"IN", "India", "Kochi"},
	"PNQ": {"IN", "India", "Pune"},
	"DAC": {"BD", "Bangladesh", "Dhaka"},
	"CGP": {"BD", "Bangladesh", "Chittagong"},
	"CMB": {"LK", "Sri Lanka", "Colombo"},
	"KTM": {"NP", "Nepal", "Kathmandu"},
	"KHI": {"PK", "Pakistan", "Karachi"},
	"LHE": {"PK", "Pakistan", "Lahore"},
	"ISB": {"PK", "Pakistan", "Islamabad"},
	"MLE": {"MV", "Maldives", "Male"},
	// North America — US West & Pacific
	"SJC": {"US", "United States", "San Jose"},
	"SFO": {"US", "United States", "San Francisco"},
	"LAX": {"US", "United States", "Los Angeles"},
	"SEA": {"US", "United States", "Seattle"},
	"PDX": {"US", "United States", "Portland"},
	"SMF": {"US", "United States", "Sacramento"},
	"SAN": {"US", "United States", "San Diego"},
	"LAS": {"US", "United States", "Las Vegas"},
	"PHX": {"US", "United States", "Phoenix"},
	"SLC": {"US", "United States", "Salt Lake City"},
	"DEN": {"US", "United States", "Denver"},
	"HNL": {"US", "United States", "Honolulu"},
	"ANC": {"US", "United States", "Anchorage"},
	"GUM": {"GU", "Guam", "Hagatna"},
	// North America — US Central & East
	"DFW": {"US", "United States", "Dallas"},
	"IAH": {"US", "United States", "Houston"},
	"AUS": {"US", "United States", "Austin"},
	"SAT": {"US", "United States", "San Antonio"},
	"ORD": {"US", "United States", "Chicago"},
	"MSP": {"US", "United States", "Minneapolis"},
	"MCI": {"US", "United States", "Kansas City"},
	"STL": {"US", "United States", "St. Louis"},
	"OMA": {"US", "United States", "Omaha"},
	"DTW": {"US", "United States", "Detroit"},
	"CMH": {"US", "United States", "Columbus"},
	"IND": {"US", "United States", "Indianapolis"},
	"BNA": {"US", "United States", "Nashville"},
	"MEM": {"US", "United States", "Memphis"},
	"OKC": {"US", "United States", "Oklahoma City"},
	"IAD": {"US", "United States", "Ashburn"},
	"EWR": {"US", "United States", "Newark"},
	"JFK": {"US", "United States", "New York"},
	"BOS": {"US", "United States", "Boston"},
	"PHL": {"US", "United States", "Philadelphia"},
	"PIT": {"US", "United States", "Pittsburgh"},
	"BUF": {"US", "United States", "Buffalo"},
	"CLT": {"US", "United States", "Charlotte"},
	"RDU": {"US", "United States", "Raleigh"},
	"ATL": {"US", "United States", "Atlanta"},
	"MIA": {"US", "United States", "Miami"},
	"TPA": {"US", "United States", "Tampa"},
	"MCO": {"US", "United States", "Orlando"},
	"JAX": {"US", "United States", "Jacksonville"},
	"TLH": {"US", "United States", "Tallahassee"},
	"RIC": {"US", "United States", "Richmond"},
	"ORF": {"US", "United States", "Norfolk"},
	"SJU": {"PR", "Puerto Rico", "San Juan"},
	// Canada & Mexico
	"YVR": {"CA", "Canada", "Vancouver"},
	"YYC": {"CA", "Canada", "Calgary"},
	"YEG": {"CA", "Canada", "Edmonton"},
	"YWG": {"CA", "Canada", "Winnipeg"},
	"YYZ": {"CA", "Canada", "Toronto"},
	"YOW": {"CA", "Canada", "Ottawa"},
	"YUL": {"CA", "Canada", "Montreal"},
	"YHZ": {"CA", "Canada", "Halifax"},
	"YXE": {"CA", "Canada", "Saskatoon"},
	"MEX": {"MX", "Mexico", "Mexico City"},
	"QRO": {"MX", "Mexico", "Queretaro"},
	"GDL": {"MX", "Mexico", "Guadalajara"},
	"MTY": {"MX", "Mexico", "Monterrey"},
	// Europe
	"LHR": {"GB", "United Kingdom", "London"},
	"MAN": {"GB", "United Kingdom", "Manchester"},
	"EDI": {"GB", "United Kingdom", "Edinburgh"},
	"DUB": {"IE", "Ireland", "Dublin"},
	"AMS": {"NL", "Netherlands", "Amsterdam"},
	"FRA": {"DE", "Germany", "Frankfurt"},
	"DUS": {"DE", "Germany", "Dusseldorf"},
	"HAM": {"DE", "Germany", "Hamburg"},
	"MUC": {"DE", "Germany", "Munich"},
	"TXL": {"DE", "Germany", "Berlin"},
	"BER": {"DE", "Germany", "Berlin"},
	"STR": {"DE", "Germany", "Stuttgart"},
	"CDG": {"FR", "France", "Paris"},
	"MRS": {"FR", "France", "Marseille"},
	"LYS": {"FR", "France", "Lyon"},
	"BOD": {"FR", "France", "Bordeaux"},
	"BRU": {"BE", "Belgium", "Brussels"},
	"LUX": {"LU", "Luxembourg", "Luxembourg"},
	"ZRH": {"CH", "Switzerland", "Zurich"},
	"GVA": {"CH", "Switzerland", "Geneva"},
	"VIE": {"AT", "Austria", "Vienna"},
	"MAD": {"ES", "Spain", "Madrid"},
	"BCN": {"ES", "Spain", "Barcelona"},
	"LIS": {"PT", "Portugal", "Lisbon"},
	"MXP": {"IT", "Italy", "Milan"},
	"FCO": {"IT", "Italy", "Rome"},
	"PMO": {"IT", "Italy", "Palermo"},
	"CPH": {"DK", "Denmark", "Copenhagen"},
	"ARN": {"SE", "Sweden", "Stockholm"},
	"GOT": {"SE", "Sweden", "Gothenburg"},
	"OSL": {"NO", "Norway", "Oslo"},
	"HEL": {"FI", "Finland", "Helsinki"},
	"TLL": {"EE", "Estonia", "Tallinn"},
	"RIX": {"LV", "Latvia", "Riga"},
	"VNO": {"LT", "Lithuania", "Vilnius"},
	"WAW": {"PL", "Poland", "Warsaw"},
	"PRG": {"CZ", "Czechia", "Prague"},
	"BTS": {"SK", "Slovakia", "Bratislava"},
	"BUD": {"HU", "Hungary", "Budapest"},
	"OTP": {"RO", "Romania", "Bucharest"},
	"SOF": {"BG", "Bulgaria", "Sofia"},
	"ATH": {"GR", "Greece", "Athens"},
	"SKG": {"GR", "Greece", "Thessaloniki"},
	"IST": {"TR", "Turkey", "Istanbul"},
	"ADB": {"TR", "Turkey", "Izmir"},
	"ZAG": {"HR", "Croatia", "Zagreb"},
	"BEG": {"RS", "Serbia", "Belgrade"},
	"LCA": {"CY", "Cyprus", "Larnaca"},
	"KEF": {"IS", "Iceland", "Reykjavik"},
	"KBP": {"UA", "Ukraine", "Kyiv"},
	"DME": {"RU", "Russia", "Moscow"},
	"LED": {"RU", "Russia", "Saint Petersburg"},
	"ALA": {"KZ", "Kazakhstan", "Almaty"},
	"GYD": {"AZ", "Azerbaijan", "Baku"},
	"TBS": {"GE", "Georgia", "Tbilisi"},
	"EVN": {"AM", "Armenia", "Yerevan"},
	// Oceania
	"SYD": {"AU", "Australia", "Sydney"},
	"MEL": {"AU", "Australia", "Melbourne"},
	"BNE": {"AU", "Australia", "Brisbane"},
	"PER": {"AU", "Australia", "Perth"},
	"ADL": {"AU", "Australia", "Adelaide"},
	"CBR": {"AU", "Australia", "Canberra"},
	"HBA": {"AU", "Australia", "Hobart"},
	"AKL": {"NZ", "New Zealand", "Auckland"},
	"CHC": {"NZ", "New Zealand", "Christchurch"},
	"NOU": {"NC", "New Caledonia", "Noumea"},
	"PPT": {"PF", "French Polynesia", "Papeete"},
	// Middle East & Africa
	"DXB": {"AE", "United Arab Emirates", "Dubai"},
	"DOH": {"QA", "Qatar", "Doha"},
	"BAH": {"BH", "Bahrain", "Manama"},
	"KWI": {"KW", "Kuwait", "Kuwait City"},
	"MCT": {"OM", "Oman", "Muscat"},
	"RUH": {"SA", "Saudi Arabia", "Riyadh"},
	"JED": {"SA", "Saudi Arabia", "Jeddah"},
	"DMM": {"SA", "Saudi Arabia", "Dammam"},
	"AMM": {"JO", "Jordan", "Amman"},
	"BGW": {"IQ", "Iraq", "Baghdad"},
	"BEY": {"LB", "Lebanon", "Beirut"},
	"TLV": {"IL", "Israel", "Tel Aviv"},
	"CAI": {"EG", "Egypt", "Cairo"},
	"JNB": {"ZA", "South Africa", "Johannesburg"},
	"CPT": {"ZA", "South Africa", "Cape Town"},
	"DUR": {"ZA", "South Africa", "Durban"},
	"NBO": {"KE", "Kenya", "Nairobi"},
	"MBA": {"KE", "Kenya", "Mombasa"},
	"LOS": {"NG", "Nigeria", "Lagos"},
	"ACC": {"GH", "Ghana", "Accra"},
	"DKR": {"SN", "Senegal", "Dakar"},
	"CMN": {"MA", "Morocco", "Casablanca"},
	"TUN": {"TN", "Tunisia", "Tunis"},
	"ALG": {"DZ", "Algeria", "Algiers"},
	"DAR": {"TZ", "Tanzania", "Dar es Salaam"},
	"EBB": {"UG", "Uganda", "Entebbe"},
	"KGL": {"RW", "Rwanda", "Kigali"},
	"MRU": {"MU", "Mauritius", "Port Louis"},
	// South & Central America
	"GRU": {"BR", "Brazil", "Sao Paulo"},
	"GIG": {"BR", "Brazil", "Rio de Janeiro"},
	"FOR": {"BR", "Brazil", "Fortaleza"},
	"BSB": {"BR", "Brazil", "Brasilia"},
	"CNF": {"BR", "Brazil", "Belo Horizonte"},
	"CWB": {"BR", "Brazil", "Curitiba"},
	"POA": {"BR", "Brazil", "Porto Alegre"},
	"REC": {"BR", "Brazil", "Recife"},
	"SSA": {"BR", "Brazil", "Salvador"},
	"EZE": {"AR", "Argentina", "Buenos Aires"},
	"COR": {"AR", "Argentina", "Cordoba"},
	"SCL": {"CL", "Chile", "Santiago"},
	"BOG": {"CO", "Colombia", "Bogota"},
	"MDE": {"CO", "Colombia", "Medellin"},
	"LIM": {"PE", "Peru", "Lima"},
	"UIO": {"EC", "Ecuador", "Quito"},
	"GYE": {"EC", "Ecuador", "Guayaquil"},
	"MVD": {"UY", "Uruguay", "Montevideo"},
	"ASU": {"PY", "Paraguay", "Asuncion"},
	"PTY": {"PA", "Panama", "Panama City"},
	"SJO": {"CR", "Costa Rica", "San Jose"},
	"GUA": {"GT", "Guatemala", "Guatemala City"},
}
