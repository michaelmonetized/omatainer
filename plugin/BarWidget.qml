import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "omatainer"

  property bool popupOpen: false

  readonly property var svc: bar && bar.shell ? bar.shell.serviceFor("omatainer") : null
  readonly property bool playing: svc ? svc.playing : false
  readonly property bool recording: svc ? svc.recording : false
  readonly property bool running: svc ? svc.running : false
  readonly property real bpm: svc ? svc.bpm : 124
  readonly property string deckA: svc ? svc.deckA : ""
  readonly property string deckB: svc ? svc.deckB : ""
  readonly property string error: svc ? svc.error : ""

  readonly property string statusSummary: {
    if (!running)
      return "engine idle"
    var bits = [Math.round(bpm) + " bpm", playing ? "playing" : "stopped"]
    if (recording)
      bits.push("recording")
    return bits.join(" · ")
  }

  readonly property string liveLabel: {
    if (root.vertical)
      return playing ? "󰐊" : "󰝚"
    if (!running)
      return "󰝚  omatainer"
    var bits = []
    if (recording)
      bits.push("REC")
    bits.push(playing ? "PLAY" : "STOP")
    bits.push(Math.round(bpm) + "bpm")
    return bits.join(" · ")
  }

  readonly property string fullTooltip: {
    var lines = []
    if (root.running) {
      lines.push("Omatainer: " + root.statusSummary)
      if (root.deckA)
        lines.push("Deck A: " + root.deckA)
      if (root.deckB)
        lines.push("Deck B: " + root.deckB)
    } else {
      lines.push("Omatainer: idle")
      if (root.error)
        lines.push("Status: " + root.error)
    }
    lines.push("Left-click: menu · Right-click: play/stop · Middle-click: tap tempo")
    return lines.join("\n")
  }

  readonly property color popupTextColor: (Commons.Color.popups && Commons.Color.popups.text) ? Commons.Color.popups.text : Commons.Color.foreground

  readonly property color liveColor: {
    if (recording)
      return Commons.Color.urgent
    if (playing)
      return root.bar ? root.bar.barForeground : Commons.Color.foreground
    return Commons.Util.alpha(root.bar ? root.bar.barForeground : Commons.Color.foreground, 0.85)
  }

  readonly property bool opened: popupOpen

  function open() { popupOpen = true }
  function close() { popupOpen = false }
  function togglePanel() { popupOpen = !popupOpen }
  function closeForPopoutSwitch() { popupOpen = false }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.liveLabel
    foreground: root.liveColor
    useActiveColor: false
    tooltipText: root.fullTooltip
    horizontalMargin: 8.75
    verticalPadding: 8.75
    Accessible.role: Accessible.Button
    Accessible.name: "Omatainer — " + root.statusSummary
    Accessible.description: "Left-click to open controls, right-click to toggle playback, middle-click to tap tempo"
    Accessible.onPressAction: root.togglePanel()

    onPressed: function(b) {
      if (b === Qt.RightButton) {
        if (root.svc)
          root.svc.togglePlay()
        else
          root.launchApp()
      } else if (b === Qt.MiddleButton) {
        if (root.svc)
          root.svc.tap()
      } else {
        root.togglePanel()
      }
    }
  }

  function launchApp() {
    if (root.svc && root.svc.launch)
      root.svc.launch()
    else if (root.bar)
      root.bar.run("omarchy-launch-or-focus org.omarchy.omatainer 'uwsm-app -- omatainer'")
  }

  PopupCard {
    id: popup
    anchorItem: button
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(280))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(8)

      Text {
        width: parent.width
        text: "Omatainer"
        textFormat: Text.PlainText
        color: root.popupTextColor
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      Text {
        width: parent.width
        text: root.statusSummary
        textFormat: Text.PlainText
        color: Commons.Util.alpha(root.popupTextColor, 0.85)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        width: parent.width
        visible: !root.running && root.error !== ""
        wrapMode: Text.WordWrap
        text: root.error
        textFormat: Text.PlainText
        color: Commons.Color.urgent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        width: parent.width
        visible: root.deckA !== "" || root.deckB !== ""
        wrapMode: Text.WordWrap
        text: "Deck A: " + (root.deckA || "empty") + "\nDeck B: " + (root.deckB || "empty")
        textFormat: Text.PlainText
        color: root.popupTextColor
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Row {
        spacing: Style.space(6)

        Button {
          id: playButton
          focusable: true
          text: root.playing ? "Stop" : "Play"
          active: root.playing
          foreground: root.popupTextColor
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          Accessible.role: Accessible.Button
          Accessible.name: root.playing ? "Stop session" : "Play session"
          Accessible.description: "Toggle Omatainer session transport"
          Accessible.onPressAction: playButton.clicked()
          onClicked: {
            if (root.svc)
              root.svc.togglePlay()
            else
              root.launchApp()
          }
        }

        Button {
          id: openButton
          focusable: true
          text: "Open"
          foreground: root.popupTextColor
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          Accessible.role: Accessible.Button
          Accessible.name: "Open Omatainer"
          Accessible.description: "Launch or focus the Omatainer desktop window"
          Accessible.onPressAction: openButton.clicked()
          onClicked: root.launchApp()
        }

        Button {
          id: tapButton
          focusable: true
          text: "Tap tempo"
          foreground: root.popupTextColor
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          Accessible.role: Accessible.Button
          Accessible.name: "Tap tempo"
          Accessible.description: "Tap to set session BPM"
          Accessible.onPressAction: tapButton.clicked()
          onClicked: if (root.svc) root.svc.tap()
        }
      }
    }
  }
}
