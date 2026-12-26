import Charts
import SwiftUI

struct ElbeProgressVerticalChartView: View {
    @Binding var yearlyDistance: Double
    @Binding var yearlyCyclingDistance: Double
    
    let theme = ChartTheme.elbe

    let milestones: [(distance: Double, location: String)] = [
        (0, "Elbquelle"),
        (30, "Vrchlabi"),
        (103, "Hradec Králové"),
        (127, "Pardubice"),
        (263, "Prag"),
        (313, "Melník"),
        (385, "Ústí nad Labem"),
        (411, "Děčín"),
        (434, "Bad Schandau"),
        (478, "Dresden"),
        (504, "Meißen"),
        (646, "Lutherstadt Wittenberg"),
        (683, "Dessau"),
        (761, "Magdeburg"),
        (843, "Stendal"),
        (910, "Wittenberge"),
        (992, "Hitzacker"),
        (1046, "Lauenburg"),
        (1105, "Hamburg"),
        (1150, "Stade"),
        (1181, "Wischhafen/Glückstadt"),
        (1239, "Cuxhaven (Bahnhof)"),
        (1300, "Ziel"),
        (1500, "Nordsee")
    ]

    let yAxisValues: [Int] = Array(stride(from: 0, through: 1500, by: 100))

    fileprivate func getCompletePath() -> ForEach<[(distance: Double, location: String)], Double, some ChartContent> {
        return // Completed Path
            ForEach(milestones.filter { $0.distance <= yearlyDistance }, id: \.distance) { milestone in
                LineMark(
                    x: .value("Meilenstein", 1),
                    y: .value("Distanz", milestone.distance)
                )
                .foregroundStyle(theme.pathColor)
            }
    }
    
    fileprivate func getRemainingPath() -> ForEach<[(distance: Double, location: String)], Double, some ChartContent> {
        return // Remaining Path
            ForEach(milestones.filter { $0.distance > yearlyDistance }, id: \.distance) { milestone in
                LineMark(
                    x: .value("Meilenstein", 1),
                    y: .value("Distanz", milestone.distance)
                )
                .foregroundStyle(theme.remainingPathColor)
            }
    }

    fileprivate func getMilestonePoints() -> ForEach<[(distance: Double, location: String)], Double, some ChartContent> {
        return // Milestone Points
            ForEach(milestones, id: \.distance) { milestone in
                PointMark(
                    x: .value("Meilenstein", 1),
                    y: .value("Distanz", milestone.distance)
                )
                .foregroundStyle(theme.milestoneColor)
                .annotation(position: .trailing, alignment: .leading) {
                    Text(milestone.location)
                        .font(.caption)
                }
            }
    }

    fileprivate func setDynamicProgressPoint() -> PointMark {
        return // 📍 Dynamic Progress Point
            PointMark(
                x: .value("Meilenstein", 1),
                y: .value("Distanz", yearlyDistance / 1000)
            )
    }

    fileprivate func setCyclingProgressPoint() -> PointMark {
        return PointMark(
            x: .value("Meilenstein", 1),
            y: .value("Distanz", yearlyCyclingDistance / 1000) // In km umrechnen
        )
    }

    fileprivate func setFigureColor() -> Color {
        return theme.figureColor
    }

    fileprivate func setBicycleColor() -> Color {
        return theme.bicycleColor
    }

    var body: some View {
        ZStack {
            VStack {
                GroupBox(
                    label: HStack {
                        Spacer()
                        Text("Dein Fortschritt an der Elbe 2025")
                        Spacer()
                    }.font(.headline)
                ) {
                    Chart {
                        getRemainingPath()
                        getCompletePath()
                        getMilestonePoints()
                        setDynamicProgressPoint()
                            .symbolSize(60)
                            .foregroundStyle(setFigureColor())
                            .annotation(position: .leading, alignment: .trailing) {
                                Image(systemName: "figure.walk")
                                    .font(.system(size: 20)) // Größe ändern
                                    .foregroundColor(setFigureColor())
                                    .padding(5)
                            }

                        setCyclingProgressPoint()
                            .symbolSize(40)
                            .foregroundStyle(setBicycleColor())
                            .annotation(position: .leading, alignment: .trailing) {
                                Image(systemName: "bicycle")
                                    .font(.system(size: 20)) // Größe ändern
                                    .foregroundColor(setBicycleColor())
                                    .padding(5)
                            }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: yAxisValues) {
                            AxisGridLine().foregroundStyle(theme.axisColor)
                            AxisTick().foregroundStyle(theme.axisColor)
                            AxisValueLabel().foregroundStyle(theme.axisColor)
                        }
                    }
                    .chartYScale(domain: 0 ... 1550)
                    .frame(height: 600)
                    .padding(20)

                    VStack {
                        Text("\(Double(yearlyDistance / 1000).formatted(.number.locale(Locale(identifier: "de_DE")).precision(.fractionLength(2)))) km von 1.500 km")
                            .font(.headline)

                        Text("\(Double(yearlyCyclingDistance / 1000).formatted(.number.locale(Locale(identifier: "de_DE")).precision(.fractionLength(2)))) km Fahrrad")
                            .font(.subheadline)
                    }
                }
                .groupBoxStyle(YellowGroupBoxStyle())
            }
            .padding(5)
        }
    }
}

struct YellowGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.content
            .padding(30)
            .background(Color(.systemGray6).opacity(0.8))
            .cornerRadius(20)
            .overlay(
                configuration.label.padding(10),
                alignment: .topLeading
            )
    }
}
