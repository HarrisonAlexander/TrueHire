<#
GenerateQuestions.ps1 - "Generate with AI" and its review dialog.

Opened from a Category's "Generate with AI" button in the Kit editor
(Category preset and fixed, the Requisition title used for context, accepted
Suggestions can also be copied into that Kit) and from the Question Library
(any Category; accepted Suggestions are only saved as Authored Questions).

The manager picks the Category and a count (1-10), optionally types a short
note to steer the AI (sent with the prompt, never saved), and clicks Generate. The
generation (lib\Generator.ps1) runs in the background with a progress line and
Cancel, so the window stays responsive. Each Suggestion then shows as a card
with an editable Probe and Guide, a flag line (filled by ticket 04 through
Add-SuggestionFlags; hidden when there are no flags), and Accept / Reject:

  Accept   Add-AuthoredQuestion (the edited text; the Suggestion is kept as a
           record). From a Kit with "Also add accepted questions to this kit"
           ticked, a copy is added to that Kit's Category and saved too.
  Reject   the Suggestion is discarded; nothing is saved.

Public:
  Show-GenerateDialog [-CategoryId] [-KitId]   checks the Engine first; modal
  New-GenerateWindow -Data [-CategoryId] [-KitId]   builds without showing (tests)

Same dialog chrome as Settings (navy header band, white footer) and only
Theme.ps1 styles and brushes. Modal dialog: handlers use param($sender, ...)
and read the dialog's UI-state hashtable from the window's .Tag (CLAUDE.md
gotchas 2 and 3); per-card identity rides on each button's .Tag.
#>

$Script:GenerateXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Generate with AI" Width="760" Height="780"
        WindowStartupLocation="CenterOwner"
        Background="{StaticResource PageBg}" FontFamily="Segoe UI">
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <Border Grid.Row="0" Background="{StaticResource TextPrimary}" Padding="20,14">
      <StackPanel>
        <TextBlock Foreground="White" FontSize="18" FontWeight="Bold" Text="Generate with AI"/>
        <TextBlock Foreground="{StaticResource BannerSubtext}" FontSize="12" TextWrapping="Wrap"
                   Text="Draft interview questions, then review each one: edit it, accept it or reject it. Nothing is kept until you accept it."/>
      </StackPanel>
    </Border>

    <Border Grid.Row="1" Style="{StaticResource Card}" Margin="20,16,20,0">
      <StackPanel>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="110"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0">
            <TextBlock Style="{StaticResource MicroLabel}" Text="CATEGORY" Margin="0,0,0,4"/>
            <ComboBox x:Name="GenCategory" Style="{StaticResource ComboField}"/>
          </StackPanel>
          <StackPanel Grid.Column="1" Margin="12,0,0,0">
            <TextBlock Style="{StaticResource MicroLabel}" Text="HOW MANY" Margin="0,0,0,4"/>
            <ComboBox x:Name="GenCount" Style="{StaticResource ComboField}"/>
          </StackPanel>
          <Button x:Name="GenGenerate" Grid.Column="2" Content="Generate" Style="{StaticResource BlueBtn}"
                  Margin="12,0,0,0" VerticalAlignment="Bottom"/>
        </Grid>
        <TextBlock Style="{StaticResource MicroLabel}" Text="STEER THE AI (OPTIONAL)" Margin="0,12,0,4"/>
        <TextBox x:Name="GenGuidance" Style="{StaticResource MultilineField}" MinHeight="44" MaxLength="500"
                 ToolTip="For example: focus on leading remote teams, or keep them suitable for entry-level roles. Don't include anything about a candidate."/>
        <TextBlock x:Name="GenContext" Style="{StaticResource Caption}" TextWrapping="Wrap" Margin="0,8,0,0"/>
        <StackPanel x:Name="GenProgress" Orientation="Horizontal" Margin="0,10,0,0" Visibility="Collapsed">
          <TextBlock x:Name="GenProgressText" Style="{StaticResource Body}" VerticalAlignment="Center"/>
          <Button x:Name="GenCancel" Content="Cancel" Style="{StaticResource GhostBtn}" Margin="12,0,0,0"/>
        </StackPanel>
        <TextBlock x:Name="GenStatus" Style="{StaticResource Body}" TextWrapping="Wrap" Margin="0,8,0,0"/>
      </StackPanel>
    </Border>

    <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="0,12,0,0">
      <StackPanel x:Name="GenList" Margin="20,0,20,16"/>
    </ScrollViewer>

    <Border Grid.Row="3" Background="White" BorderBrush="{StaticResource CardBorder}"
            BorderThickness="0,1,0,0" Padding="20,12">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <CheckBox x:Name="GenAddToKit" Grid.Column="0" VerticalAlignment="Center" IsChecked="True" Visibility="Collapsed"
                  Content="Also add accepted questions to this kit"/>
        <Button x:Name="GenClose" Grid.Column="1" Content="Done" Style="{StaticResource PrimaryBtn}"/>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

function _GenRes([string]$Key) {
    # Theme resources only (no new colours or styles).
    try { return [System.Windows.Application]::Current.FindResource($Key) } catch { return $null }
}

function _GenSetStatus {
    param($Ui, [string]$Text, [string]$BrushKey = 'TextMuted')
    $Ui.Status.Text = $Text
    $Ui.Status.Foreground = _GenRes $BrushKey
    $Ui.Status.Visibility = if ($Text) { 'Visible' } else { 'Collapsed' }
}

function New-GenerateWindow {
    <#
    Builds the review dialog and wires it. Returns @{ Window; Ui }.
    $Ui.Cards is an ordered map of Suggestion id -> @{ Suggestion; Card; Probe;
    Guide; Flags; State; Accept; Reject }. $Ui.Accepted lists the stored
    Authored Questions; $Ui.KitChanged is $true once a copy went into the Kit,
    and $Ui.KitQuestionIds lists those copies (the Kit editor scrolls to them).
    #>
    param([Parameter(Mandatory)]$Data, [string]$CategoryId, [string]$KitId)
    if (-not $Data.Settings) { $Data.Settings = [pscustomobject]@{} }
    $w = ConvertTo-Window -Xaml $Script:GenerateXaml
    $kit = if ($KitId) { Get-KitById $Data $KitId } else { $null }
    $job = if ($kit) { Get-JobById $Data $kit.jobReqId } else { $null }
    $ui = @{
        Data = $Data; Window = $w; Kit = $kit; RequisitionTitle = $(if ($job) { [string]$job.title } else { '' })
        Gen = $null; Cards = [ordered]@{}; Accepted = New-Object System.Collections.ArrayList; KitChanged = $false; Seq = 0
        KitQuestionIds = New-Object System.Collections.ArrayList
        Category = $w.FindName('GenCategory'); CountBox = $w.FindName('GenCount'); Generate = $w.FindName('GenGenerate')
        Guidance = $w.FindName('GenGuidance')
        Context = $w.FindName('GenContext'); Progress = $w.FindName('GenProgress'); ProgressText = $w.FindName('GenProgressText')
        Cancel = $w.FindName('GenCancel'); Status = $w.FindName('GenStatus'); List = $w.FindName('GenList')
        AddToKit = $w.FindName('GenAddToKit'); Close = $w.FindName('GenClose')
    }
    $w.Tag = $ui

    # Category list: the Catalog's Categories by display name. From a Kit the Category is fixed.
    $preset = Get-GenerateCategory $Data $CategoryId
    foreach ($cc in @($Data.Catalog.categories | Where-Object { $_ } | Sort-Object { [string]$_.displayName })) {
        $item = New-Object System.Windows.Controls.ComboBoxItem
        $item.Content = Get-CatalogCategoryName $cc
        $item.Tag = [string]$cc.id
        [void]$ui.Category.Items.Add($item)
        if ($preset -and [string]$cc.id -eq [string]$preset.id) { $ui.Category.SelectedItem = $item }
    }
    if (-not $ui.Category.SelectedItem -and $ui.Category.Items.Count) { $ui.Category.SelectedIndex = 0 }
    $ui.CategoryLocked = [bool]($kit -and $preset)
    $ui.Category.IsEnabled = -not $ui.CategoryLocked
    for ($i = 1; $i -le 10; $i++) { [void]$ui.CountBox.Items.Add([string]$i) }
    $ui.CountBox.SelectedIndex = 2   # 3

    $ctx = if ($ui.RequisitionTitle) { "For the $($ui.RequisitionTitle) requisition. " } else { '' }
    $ui.Context.Text = $ctx + 'No candidate information is sent, so keep candidate details out of the note above.'
    if ($kit) { $ui.AddToKit.Visibility = 'Visible' }

    $problem = Get-GenerateEngineProblem $Data.Settings
    if ($problem) { $ui.Generate.IsEnabled = $false; _GenSetStatus $ui $problem 'OrangeWarn' }
    else { _GenSetStatus $ui '' }

    $ui.Generate.Add_Click({
        param($sender, $eventArgs)
        Start-GenerateDialogRun ([System.Windows.Window]::GetWindow($sender).Tag)
    })
    $ui.Cancel.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        if ($u.Gen) { $u.Cancel.IsEnabled = $false; $u.ProgressText.Text = 'Cancelling...'; Stop-QuestionGeneration $u.Gen }
    })
    $ui.Close.Add_Click({
        param($sender, $eventArgs)
        [System.Windows.Window]::GetWindow($sender).Close()
    })
    $w.Add_Closing({
        param($sender, $eventArgs)
        if ($sender.Tag.Gen) { Stop-QuestionGeneration $sender.Tag.Gen }
    })
    @{ Window = $w; Ui = $ui }
}

function Start-GenerateDialogRun {
    <# Generate: starts the background generation and shows the progress line with Cancel. #>
    param($Ui)
    if ($Ui.Gen) { return }
    $catId = if ($Ui.Category.SelectedItem) { [string]$Ui.Category.SelectedItem.Tag } else { '' }
    $count = [int]$Ui.CountBox.SelectedItem
    try {
        $Ui.Gen = Start-QuestionGeneration -Data $Ui.Data -CategoryId $catId -Count $count -RequisitionTitle $Ui.RequisitionTitle -Guidance $Ui.Guidance.Text -Context $Ui -OnComplete {
            param($Result, $u)
            # Runs on the UI thread; $u is this dialog's UI-state hashtable (passed as -Context).
            Complete-GenerateDialogRun $u $Result
        }
    } catch {
        _GenSetStatus $Ui $_.Exception.Message 'RedAlert'
        return
    }
    $label = (Get-AiEngineDef $Ui.Gen.Request.Engine).Label
    $plural = if ($count -eq 1) { 'question' } else { 'questions' }
    $Ui.ProgressText.Text = "Drafting $count $plural with $label..."
    $Ui.Progress.Visibility = 'Visible'
    $Ui.Cancel.IsEnabled = $true
    $Ui.Generate.IsEnabled = $false
    $Ui.Category.IsEnabled = $false
    $Ui.CountBox.IsEnabled = $false
    $Ui.Guidance.IsEnabled = $false
    _GenSetStatus $Ui ''
}

function Complete-GenerateDialogRun {
    <# The generation finished: show its Suggestions as cards, or a plain-English message. #>
    param($Ui, $Result)
    $Ui.Gen = $null
    $Ui.Progress.Visibility = 'Collapsed'
    $Ui.Generate.IsEnabled = $true
    $Ui.CountBox.IsEnabled = $true
    $Ui.Guidance.IsEnabled = $true
    $Ui.Category.IsEnabled = -not $Ui.CategoryLocked
    switch ($Result.Status) {
        'ok' {
            foreach ($s in @($Result.Suggestions)) { [void](_GenAddCard $Ui $s) }
            $n = @($Result.Suggestions).Count
            _GenSetStatus $Ui ("{0} suggestion{1} ready. Edit any of them, then accept or reject each one." -f $n, $(if ($n -eq 1) { '' } else { 's' })) 'TextMuted'
        }
        'cancelled' { _GenSetStatus $Ui 'Cancelled. Nothing was saved.' 'TextMuted' }
        default     { _GenSetStatus $Ui $Result.Error 'RedAlert' }
    }
}

function _GenRenderFlags {
    <#
    The per-Suggestion flag line. Ticket 04 sets $Suggestion.flags to
    @( @{ kind; reason } ... ) via Add-SuggestionFlags; each renders as a
    warning line here. Hidden when there are none. Flags never block Accept.
    #>
    param($Panel, $Suggestion)
    $Panel.Children.Clear()
    foreach ($f in @($Suggestion.flags)) {
        if (-not $f) { continue }
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Style = _GenRes 'Caption'
        $tb.TextWrapping = 'Wrap'
        $tb.Foreground = _GenRes 'OrangeWarn'
        $tb.FontWeight = 'SemiBold'
        $tb.Text = '[!] ' + [string]$f.reason
        [void]$Panel.Children.Add($tb)
    }
    $Panel.Visibility = if ($Panel.Children.Count) { 'Visible' } else { 'Collapsed' }
}

function _GenAddCard {
    param($Ui, $Suggestion)
    $Ui.Seq++
    $card = New-Object System.Windows.Controls.Border
    $card.Style = _GenRes 'Card'
    $card.Margin = '0,0,0,12'
    $stack = New-Object System.Windows.Controls.StackPanel
    $card.Child = $stack

    $head = New-Object System.Windows.Controls.Grid
    $h1 = New-Object System.Windows.Controls.ColumnDefinition; $h1.Width = '*'
    $h2 = New-Object System.Windows.Controls.ColumnDefinition; $h2.Width = 'Auto'
    [void]$head.ColumnDefinitions.Add($h1); [void]$head.ColumnDefinitions.Add($h2)
    $title = New-Object System.Windows.Controls.TextBlock
    $title.Style = _GenRes 'MicroLabel'
    $title.Text = ('SUGGESTION {0}  ' -f $Ui.Seq) + [char]0x00B7 + '  ' + ([string]$Suggestion.category_name).ToUpperInvariant()
    $title.VerticalAlignment = 'Center'
    [void]$head.Children.Add($title)
    $state = New-Object System.Windows.Controls.TextBlock
    $state.Style = _GenRes 'Caption'
    $state.VerticalAlignment = 'Center'
    $state.TextWrapping = 'Wrap'
    [System.Windows.Controls.Grid]::SetColumn($state, 1)
    [void]$head.Children.Add($state)
    [void]$stack.Children.Add($head)

    # Flag line (ticket 04): sits between the header and the Probe.
    $flags = New-Object System.Windows.Controls.StackPanel
    $flags.Margin = '0,6,0,0'
    _GenRenderFlags $flags $Suggestion
    [void]$stack.Children.Add($flags)

    $pl = New-Object System.Windows.Controls.TextBlock
    $pl.Style = _GenRes 'MicroLabel'; $pl.Text = 'PROBE'; $pl.Margin = '0,10,0,4'
    [void]$stack.Children.Add($pl)
    $probe = New-Object System.Windows.Controls.TextBox
    $probe.Style = _GenRes 'MultilineField'
    $probe.MinHeight = 56
    $probe.Text = [string]$Suggestion.probe
    [void]$stack.Children.Add($probe)

    $gl = New-Object System.Windows.Controls.TextBlock
    $gl.Style = _GenRes 'MicroLabel'; $gl.Text = 'INTERVIEWER GUIDE'; $gl.Margin = '0,10,0,4'
    [void]$stack.Children.Add($gl)
    $guide = New-Object System.Windows.Controls.TextBox
    $guide.Style = _GenRes 'MultilineField'
    $guide.MinHeight = 56
    $guide.Text = [string]$Suggestion.guide
    [void]$stack.Children.Add($guide)

    $btns = New-Object System.Windows.Controls.StackPanel
    $btns.Orientation = 'Horizontal'
    $btns.HorizontalAlignment = 'Right'
    $btns.Margin = '0,10,0,0'
    $reject = New-Object System.Windows.Controls.Button
    $reject.Content = 'Reject'; $reject.Style = _GenRes 'GhostBtn'; $reject.Margin = '0,0,8,0'
    $reject.Tag = [string]$Suggestion.id
    $reject.ToolTip = 'Discard this suggestion. Nothing is saved.'
    $accept = New-Object System.Windows.Controls.Button
    $accept.Content = 'Accept'; $accept.Style = _GenRes 'PrimaryBtn'
    $accept.Tag = [string]$Suggestion.id
    $accept.ToolTip = 'Save this question (as edited) as an Authored Question.'
    [void]$btns.Children.Add($reject); [void]$btns.Children.Add($accept)
    [void]$stack.Children.Add($btns)

    $reject.Add_Click({
        param($sender, $eventArgs)
        Deny-GenerateSuggestion ([System.Windows.Window]::GetWindow($sender).Tag) ([string]$sender.Tag)
    })
    $accept.Add_Click({
        param($sender, $eventArgs)
        Approve-GenerateSuggestion ([System.Windows.Window]::GetWindow($sender).Tag) ([string]$sender.Tag)
    })

    $entry = @{ Suggestion = $Suggestion; Card = $card; Probe = $probe; Guide = $guide; Flags = $flags; State = $state; Accept = $accept; Reject = $reject }
    $Ui.Cards[[string]$Suggestion.id] = $entry
    [void]$Ui.List.Children.Add($card)
    $entry
}

function Approve-GenerateSuggestion {
    <#
    Accept: saves the card's (edited) Probe and Guide as an Authored Question.
    From a Kit with "Also add accepted questions to this kit" ticked, also
    copies it into the Kit's Category and saves kits.json.
    #>
    param($Ui, [string]$Id)
    $c = $Ui.Cards[$Id]
    if (-not $c -or $c.Accepted) { return }
    $probe = $c.Probe.Text.Trim(); $guide = $c.Guide.Text.Trim()
    if (-not $probe -or -not $guide) {
        $c.State.Foreground = _GenRes 'RedAlert'
        $c.State.Text = if (-not $probe) { 'Write a Probe before accepting.' } else { 'Write a Guide before accepting.' }
        return
    }
    $record = @{}
    foreach ($k in $c.Suggestion.Keys) { $record[$k] = $c.Suggestion[$k] }
    $record.probe = $probe; $record.guide = $guide; $record.status = 'accepted'
    try {
        $aq = Add-AuthoredQuestion -Data $Ui.Data -CategoryId ([string]$c.Suggestion.category_id) -Probe $probe -Guide $guide -Suggestion $record
    } catch {
        $c.State.Foreground = _GenRes 'RedAlert'
        $c.State.Text = 'Could not save: ' + $_.Exception.Message
        return
    }
    [void]$Ui.Accepted.Add($aq)
    $where = 'Saved as an Authored Question'
    if ($Ui.Kit -and $Ui.AddToKit.IsChecked) {
        # Snapshot the Kit's category list and each bucket's question list, so a
        # failed save can put memory back the way kits.json still has it.
        $undo = @(foreach ($b in @($Ui.Kit.categories)) { if ($b) { @{ Bucket = $b; Questions = $b.questions } } })
        $undoCats = $Ui.Kit.categories
        try {
            $kq = Add-AuthoredQuestionToKit -Kit $Ui.Kit -Question $aq
            Save-Kits $Ui.Data -ThrowOnError
            $Ui.KitChanged = $true
            [void]$Ui.KitQuestionIds.Add([string]$kq.id)
            $where += ' and added to this kit'
        } catch {
            $Ui.Kit.categories = $undoCats
            foreach ($u in $undo) { $u.Bucket.questions = $u.Questions }
            $where += (', but it could not be added to this kit because the kit could not be saved ({0}). The kit is unchanged' -f $_.Exception.Message.TrimEnd('.'))
        }
    }
    $c.Accepted = $true
    $c.Probe.IsReadOnly = $true; $c.Guide.IsReadOnly = $true
    $c.Accept.Visibility = 'Collapsed'; $c.Reject.Visibility = 'Collapsed'
    $c.State.Foreground = _GenRes 'GreenOk'
    $c.State.Text = "Accepted. $where."
    if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
        Write-TrueHireLog -Level INFO -Source 'Generate' -Message ("accepted {0} as {1}{2}" -f $Id, $aq.id, $(if ($Ui.KitChanged) { ' (+kit copy)' } else { '' }))
    }
}

function Deny-GenerateSuggestion {
    <# Reject: the Suggestion is discarded. Nothing is saved. #>
    param($Ui, [string]$Id)
    $c = $Ui.Cards[$Id]
    if (-not $c -or $c.Accepted) { return }
    [void]$Ui.List.Children.Remove($c.Card)
    $Ui.Cards.Remove($Id)
}

function Show-GenerateDialog {
    <#
    "Generate with AI" entry point for the Kit editor (-CategoryId -KitId) and
    the Question Library (no args). With no usable Engine it explains how to
    set one up and offers to open Settings instead of failing. After the
    dialog closes, re-renders the calling view when anything was accepted.
    #>
    param([string]$CategoryId, [string]$KitId, $Data)
    if (-not $Data) { $Data = $Script:ShellData }
    $problem = Get-GenerateEngineProblem $Data.Settings
    if ($problem) {
        $ans = [System.Windows.MessageBox]::Show(($problem + "`n`nOpen Settings now?"), 'Generate with AI', 'YesNo', 'Information')
        if ($ans -ne 'Yes') { return }
        [void](Show-SettingsDialog -Data $Data)
        if (Get-GenerateEngineProblem $Data.Settings) { return }
    }
    $built = New-GenerateWindow -Data $Data -CategoryId $CategoryId -KitId $KitId
    if ($Script:Shell) { $built.Window.Owner = $Script:Shell }
    [void]$built.Window.ShowDialog()
    $n = $built.Ui.Accepted.Count
    if ($n -gt 0) {
        if (Get-Command Set-ShellStatus -ErrorAction SilentlyContinue) {
            $suffix = if ($built.Ui.KitChanged) { ' and added to the kit' } else { '' }
            Set-ShellStatus ("{0} authored question{1} saved{2}." -f $n, $(if ($n -eq 1) { '' } else { 's' }), $suffix)
        }
        # Scroll the Kit editor to the copies added to the kit, and highlight them.
        if ($built.Ui.KitQuestionIds.Count -and (Get-Command Set-KitScrollTarget -ErrorAction SilentlyContinue)) {
            Set-KitScrollTarget ([string[]]$built.Ui.KitQuestionIds) -Flash
        }
        if (Get-Command Show-View -ErrorAction SilentlyContinue) { Show-View $(if ($KitId) { 'TabKits' } else { 'TabLibrary' }) }
    }
}
