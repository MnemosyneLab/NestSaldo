import SwiftUI

struct ReturnCalendarExample: View {
    let strings: AppLocalization

    var body: some View {
        ReturnCalendarChart(data: ReturnCalendarSample.year, strings: strings)
    }
}
