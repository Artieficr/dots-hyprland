import qs.modules.common
import qs.modules.common.widgets
import qs.services
import Quickshell.Io
import QtQuick
import QtQuick.Layouts

Item {
    id: root
    property bool borderless: Config.options.bar.borderless
    property bool showDate: Config.options.bar.verbose
    property bool recording: false
    implicitWidth: rowLayout.implicitWidth
    implicitHeight: Appearance.sizes.barHeight

    RowLayout {
        id: rowLayout
        anchors.centerIn: parent
        spacing: 4

        StyledText {
            font.pixelSize: Appearance.font.pixelSize.large
            color: Appearance.colors.colOnLayer1
            text: DateTime.time
        }

        StyledText {
            visible: root.showDate
            font.pixelSize: Appearance.font.pixelSize.small
            color: Appearance.colors.colOnLayer1
            text: "•"
        }

        StyledText {
            visible: root.showDate
            font.pixelSize: Appearance.font.pixelSize.small
            color: Appearance.colors.colOnLayer1
            text: DateTime.longDate
        }
    }

    // Red dot that blinks while wf-recorder (record.sh) is running
    Rectangle {
        visible: root.recording && Config.options.bar.utilButtons.showRecordingIndicator
        anchors.left: parent.left
        anchors.leftMargin: 6
        anchors.verticalCenter: parent.verticalCenter
        implicitWidth: 8
        implicitHeight: 8
        radius: 4
        color: "#f44336"
        SequentialAnimation on opacity {
            running: root.recording
            loops: Animation.Infinite
            NumberAnimation { to: 0.2; duration: 600; easing.type: Easing.InOutSine }
            NumberAnimation { to: 1; duration: 600; easing.type: Easing.InOutSine }
        }
    }

    Timer {
        interval: 1000
        running: Config.options.bar.utilButtons.showRecordingIndicator
        repeat: true
        triggeredOnStart: true
        onTriggered: recordingCheck.running = true
    }

    Process {
        id: recordingCheck
        command: ["pgrep", "-x", "wf-recorder"]
        onExited: (exitCode) => root.recording = (exitCode === 0)
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: !Config.options.bar.tooltips.clickToShow

        ClockWidgetPopup {
            hoverTarget: mouseArea
        }
    }
}
