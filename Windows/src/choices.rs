//! Things found for them to pick from, shown as cards. The Mac's twin is Options.swift. Picking one is an ordinary request
//! in their own name, so saying "the second one" does exactly the same.

use serde_json::Value;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Item {
    pub name: String,
    pub price: String,
    pub note: String,
    pub url: String,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Choices {
    pub items: Vec<Item>,
    /// Which of the two a booking still needs.
    pub day: bool,
    pub people: bool,
    pub chosen: Option<u8>,
    /// Today and the chosen day, as days since 1970.
    pub today: i64,
    pub when: i64,
    pub count: u8,
}

const WEEKDAYS: [&str; 7] = ["Thursday", "Friday", "Saturday", "Sunday", "Monday", "Tuesday", "Wednesday"];
const MONTHS: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

/// Days since 1970 of a date, and back. Howard Hinnant's civil calendar sums.
pub fn days(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let (era, yoe) = (y.div_euclid(400), y.rem_euclid(400));
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + d - 1;
    era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
}
fn civil(z: i64) -> (i64, usize, i64) {
    let z = z + 719468;
    let (era, doe) = (z.div_euclid(146097), z.rem_euclid(146097));
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { yoe + era * 400 + 1 } else { yoe + era * 400 }, m as usize, doy - (153 * mp + 2) / 5 + 1)
}

impl Choices {
    pub fn of(v: &Value, today: i64) -> Option<Choices> {
        let text = |item: &Value, key: &str| item[key].as_str().unwrap_or("").to_string();
        let items: Vec<Item> = v["items"].as_array()?.iter()
            .map(|i| Item { name: text(i, "name"), price: text(i, "price"), note: text(i, "note"), url: text(i, "url") })
            // Only the web is opened from a card.
            .filter(|i| !i.name.is_empty() && (i.url.starts_with("https://") || i.url.starts_with("http://")))
            .take(5).collect();
        let needs = |what: &str| v["needs"].as_array().is_some_and(|n| n.iter().any(|x| x == what));
        (!items.is_empty()).then(|| Choices { items, day: needs("day"), people: needs("people"), chosen: None, today, when: today + 1, count: 2 })
    }
    /// A day or a number is still wanted, so a tap only chooses and Continue sends.
    pub fn asks(&self) -> bool { self.day || self.people }
    pub fn day_short(&self) -> String {
        let (_, m, d) = civil(self.when);
        format!("{} {d} {}", &WEEKDAYS[self.when.rem_euclid(7) as usize][..3], &MONTHS[m - 1][..3])
    }
    pub fn request(&self, n: usize, also: &str) -> Option<String> {
        let mut said = format!("Option {}, {}", n + 1, self.items.get(n)?.name);
        if self.day {
            let (y, m, d) = civil(self.when);
            said += &format!(", on {} {d} {} {y}", WEEKDAYS[self.when.rem_euclid(7) as usize], MONTHS[m - 1]);
        }
        if self.people { said += &format!(", for {} {}", self.count, if self.count == 1 { "person" } else { "people" }); }
        if !also.trim().is_empty() { said += &format!(". {}", also.trim()); }
        Some(said)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_pick_is_said_the_way_the_mac_says_it() {
        let found = json!({"needs": ["day", "people"], "items": [{"name": "Sunrise flight", "price": "$299", "url": "https://a.example"}, {"name": "No page", "url": "file:///c:/x"}]});
        let mut c = Choices::of(&found, days(2027, 1, 15)).unwrap();
        assert_eq!((c.items.len(), c.asks(), c.day_short().as_str()), (1, true, "Sat 16 Jan"));
        assert_eq!(c.request(0, "").unwrap(), "Option 1, Sunrise flight, on Saturday 16 January 2027, for 2 people");
        (c.day, c.count) = (false, 1);
        assert_eq!(c.request(0, "with breakfast").unwrap(), "Option 1, Sunrise flight, for 1 person. with breakfast");
        assert_eq!(c.request(3, ""), None);
        assert!(Choices::of(&json!({"items": []}), 0).is_none());
        assert_eq!(civil(days(2028, 2, 29)), (2028, 2, 29));
    }
}
