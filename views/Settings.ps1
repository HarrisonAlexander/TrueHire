<#
Settings.ps1 - the Settings dialog (opened from "Settings" in the status bar).
It holds one section today, "AI": which Engine drafts interview questions,
its model, API keys and a Test button. Same dialog chrome and theme styles
as the app's other dialogs (navy header band, white footer, Theme.ps1 styles).

Public:
  Show-SettingsDialog [-Data]       modal; returns $true when the manager saved
  New-SettingsWindow -Data          builds the window without showing it (smoke tests)

The engine choice and models are saved to settings.json on Save. API keys are
saved immediately when the manager clicks "Save key" (DPAPI, lib\Secrets.ps1)
and are never displayed again: only a masked form with Replace / Remove.
The Test button runs in the background (Start-AiTurn -Mode test), so the
window stays responsive; closing the dialog cancels a running test.

This is a modal dialog, so its handlers may read the builder's locals
(CLAUDE.md gotcha 3); they use param($sender, $eventArgs) and no
.GetNewClosure() (gotcha 2).
#>

$Script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Settings" Width="640" Height="640"
        WindowStartupLocation="CenterOwner"
        Background="{StaticResource PageBg}" FontFamily="Segoe UI">
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <Border Grid.Row="0" Background="{StaticResource TextPrimary}" Padding="20,14">
      <StackPanel>
        <TextBlock Foreground="White" FontSize="18" FontWeight="Bold" Text="Settings"/>
        <TextBlock Foreground="{StaticResource BannerSubtext}" FontSize="12" TextWrapping="Wrap"
                   Text="Choose how TrueHire reaches an AI to draft interview questions."/>
      </StackPanel>
    </Border>

    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
      <Border Style="{StaticResource Card}" Margin="20,16,20,16" VerticalAlignment="Top">
        <StackPanel>
          <TextBlock Style="{StaticResource H3}" Text="AI"/>
          <TextBlock Style="{StaticResource Caption}" TextWrapping="Wrap" Margin="0,4,0,14"
                     Text="Used only to draft interview questions, which you review before they are kept. No candidate information is ever sent."/>

          <TextBlock Style="{StaticResource MicroLabel}" Text="ENGINE" Margin="0,0,0,4"/>
          <ComboBox x:Name="AiEngine" Style="{StaticResource ComboField}"/>
          <TextBlock x:Name="AiEngineStatus" Style="{StaticResource Caption}" TextWrapping="Wrap" Margin="0,6,0,0"/>

          <StackPanel x:Name="AiModelPanel" Margin="0,14,0,0">
            <TextBlock Style="{StaticResource MicroLabel}" Text="MODEL" Margin="0,0,0,4"/>
            <TextBox x:Name="AiModel" Style="{StaticResource Field}"/>
            <TextBlock x:Name="AiModelHint" Style="{StaticResource Caption}" TextWrapping="Wrap" Margin="0,4,0,0"/>
          </StackPanel>

          <StackPanel x:Name="AiKeyPanel" Margin="0,14,0,0">
            <TextBlock Style="{StaticResource MicroLabel}" Text="API KEY" Margin="0,0,0,4"/>
            <Grid x:Name="AiKeySaved">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock x:Name="AiKeyMasked" Grid.Column="0" Style="{StaticResource Body}" VerticalAlignment="Center"/>
              <Button x:Name="AiKeyReplace" Grid.Column="1" Content="Replace" Style="{StaticResource GhostBtn}" Margin="8,0,0,0"/>
              <Button x:Name="AiKeyRemove" Grid.Column="2" Content="Remove" Style="{StaticResource GhostBtn}" Margin="8,0,0,0"/>
            </Grid>
            <Grid x:Name="AiKeyEntry">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <Border Grid.Column="0" Background="White" BorderBrush="{StaticResource FieldBorder}" BorderThickness="1" CornerRadius="6" MinHeight="34">
                <PasswordBox x:Name="AiKeyInput" BorderThickness="0" Background="Transparent" Padding="10,7"
                             FontSize="13" Foreground="{StaticResource TextBody}" VerticalContentAlignment="Center"/>
              </Border>
              <Button x:Name="AiKeySave" Grid.Column="1" Content="Save key" Style="{StaticResource BlueBtn}" Margin="8,0,0,0"/>
              <Button x:Name="AiKeyCancel" Grid.Column="2" Content="Cancel" Style="{StaticResource GhostBtn}" Margin="8,0,0,0"/>
            </Grid>
            <TextBlock Style="{StaticResource Caption}" TextWrapping="Wrap" Margin="0,4,0,0"
                       Text="Stored encrypted for your Windows account on this PC only, and never shown in full again."/>
          </StackPanel>

          <StackPanel Orientation="Horizontal" Margin="0,16,0,0">
            <Button x:Name="AiTest" Content="Test" Style="{StaticResource GhostBtn}"/>
            <Button x:Name="AiTestCancel" Content="Cancel test" Style="{StaticResource LinkBtn}" Margin="8,0,0,0" Visibility="Collapsed"/>
          </StackPanel>
          <TextBlock x:Name="AiTestResult" Style="{StaticResource Body}" TextWrapping="Wrap" Margin="0,8,0,0"/>
        </StackPanel>
      </Border>
    </ScrollViewer>

    <Border Grid.Row="2" Background="White" BorderBrush="{StaticResource CardBorder}"
            BorderThickness="0,1,0,0" Padding="20,12">
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
        <Button x:Name="SettingsCancel" Content="Cancel" Style="{StaticResource GhostBtn}" Margin="0,0,8,0"/>
        <Button x:Name="SettingsSave" Content="Save" Style="{StaticResource PrimaryBtn}"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@

function _SettingsBrush([string]$Key) {
    # Theme brushes only (no new colours): GreenOk / RedAlert / TextMuted / TextBody.
    try { return [System.Windows.Application]::Current.FindResource($Key) } catch { return $null }
}

function _SettingsShowEngine {
    <# Repaints the engine-dependent parts of the AI section for $Ui.Selected. #>
    param($Ui)
    $name = $Ui.Selected
    $status = $null
    foreach ($s in @(Get-AiEngineStatus $Ui.Data.Settings)) { if ($s.Name -eq $name) { $status = $s } }
    $Ui.TestResult.Text = ''
    if (-not $status) {
        $Ui.EngineStatus.Text = 'No AI engine is set up. "Generate with AI" stays unavailable until you choose one.'
        $Ui.ModelPanel.Visibility = 'Collapsed'
        $Ui.KeyPanel.Visibility = 'Collapsed'
        $Ui.Test.IsEnabled = $false
        return
    }
    $Ui.EngineStatus.Text = $status.Detail
    $Ui.EngineStatus.Foreground = if ($status.Available) { _SettingsBrush 'TextMuted' } else { _SettingsBrush 'OrangeWarn' }
    $Ui.ModelPanel.Visibility = 'Visible'
    $Ui.Model.Text = [string]$Ui.Models[$name]
    $Ui.ModelHint.Text = if ($status.Kind -eq 'cli') { 'Optional. Leave blank to use the CLI''s own default model.' }
                         elseif ($name -eq 'openrouter') { 'Required. An OpenRouter model id, e.g. provider/model-name.' }
                         else { 'Required. The model id this API should run.' }
    $Ui.Test.IsEnabled = ($null -eq $Ui.TestJob)
    if ($status.Kind -eq 'api') {
        $Ui.KeyPanel.Visibility = 'Visible'
        $Ui.KeyInput.Password = ''
        if ($status.MaskedKey -and -not $Ui.Replacing) {
            $Ui.KeyMasked.Text = $status.MaskedKey
            $Ui.KeySaved.Visibility = 'Visible'; $Ui.KeyEntry.Visibility = 'Collapsed'
        } else {
            $Ui.KeySaved.Visibility = 'Collapsed'; $Ui.KeyEntry.Visibility = 'Visible'
            $Ui.KeyCancel.Visibility = if ($status.MaskedKey) { 'Visible' } else { 'Collapsed' }
        }
    } else {
        $Ui.KeyPanel.Visibility = 'Collapsed'
    }
}

function _SettingsEngineItems {
    <# ComboBox items: "None" plus one per Engine, labelled with its availability. Tag = engine name ('' = none). #>
    param($Ui)
    $Ui.Engine.Items.Clear()
    $none = New-Object System.Windows.Controls.ComboBoxItem
    $none.Content = 'None'; $none.Tag = ''
    [void]$Ui.Engine.Items.Add($none)
    foreach ($s in @(Get-AiEngineStatus $Ui.Data.Settings)) {
        $item = New-Object System.Windows.Controls.ComboBoxItem
        $suffix = if ($s.Available) { '' } elseif ($s.Kind -eq 'cli') { ' (not installed)' } else { ' (needs an API key)' }
        $item.Content = $s.Label + $suffix
        $item.Tag = $s.Name
        [void]$Ui.Engine.Items.Add($item)
    }
    foreach ($item in $Ui.Engine.Items) { if ([string]$item.Tag -eq [string]$Ui.Selected) { $Ui.Engine.SelectedItem = $item } }
}

function _SettingsRefreshLabels {
    # Re-label the engine list after a key change without firing a re-selection repaint.
    param($Ui)
    $Ui.Refreshing = $true
    try { _SettingsEngineItems $Ui } finally { $Ui.Refreshing = $false }
}

function New-SettingsWindow {
    <#
    Builds the Settings window and wires it. Returns @{ Window; Ui }. $Ui.Saved
    is $true after Save. Kept separate from Show-SettingsDialog so the smoke
    test can build and drive it headlessly.
    #>
    param([Parameter(Mandatory)]$Data)
    if (-not $Data.Settings) { $Data.Settings = [pscustomobject]@{} }
    $w = ConvertTo-Window -Xaml $Script:SettingsXaml
    $cfg = Get-AiConfig $Data.Settings
    $ui = @{
        Data = $Data; Window = $w; Saved = $false; Selected = $cfg.Engine; Models = $cfg.Models.Clone()
        Replacing = $false; Refreshing = $false; TestJob = $null
    }
    foreach ($n in 'AiEngine', 'AiEngineStatus', 'AiModelPanel', 'AiModel', 'AiModelHint', 'AiKeyPanel', 'AiKeySaved', 'AiKeyMasked',
                   'AiKeyReplace', 'AiKeyRemove', 'AiKeyEntry', 'AiKeyInput', 'AiKeySave', 'AiKeyCancel', 'AiTest', 'AiTestCancel',
                   'AiTestResult') {
        $ui[$n.Substring(2)] = $w.FindName($n)
    }
    $ui.SettingsCancel = $w.FindName('SettingsCancel'); $ui.SettingsSave = $w.FindName('SettingsSave')
    $w.Tag = $ui

    _SettingsRefreshLabels $ui
    _SettingsShowEngine $ui

    # Every handler reads its state from the window's Tag ($sender is a child control).
    $ui.Engine.Add_SelectionChanged({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        if ($u.Refreshing -or -not $sender.SelectedItem) { return }
        if ($u.Selected) { $u.Models[$u.Selected] = $u.Model.Text.Trim() }
        $u.Selected = [string]$sender.SelectedItem.Tag
        $u.Replacing = $false
        _SettingsShowEngine $u
    })
    $ui.Model.Add_TextChanged({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        if ($u.Selected) { $u.Models[$u.Selected] = $sender.Text.Trim() }
    })
    $ui.KeyReplace.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        $u.Replacing = $true; _SettingsShowEngine $u; $u.KeyInput.Focus() | Out-Null
    })
    $ui.KeyCancel.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        $u.Replacing = $false; _SettingsShowEngine $u
    })
    $ui.KeySave.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        $key = $u.KeyInput.Password
        if (-not $key -or -not $key.Trim()) { $u.TestResult.Foreground = _SettingsBrush 'RedAlert'; $u.TestResult.Text = 'Paste an API key first.'; return }
        try { Set-AiKey -Provider $u.Selected -Key $key }
        catch { $u.TestResult.Foreground = _SettingsBrush 'RedAlert'; $u.TestResult.Text = 'The key could not be saved: ' + $_.Exception.Message; return }
        $u.KeyInput.Password = ''
        $u.Replacing = $false
        _SettingsRefreshLabels $u
        _SettingsShowEngine $u
        $u.TestResult.Foreground = _SettingsBrush 'GreenOk'; $u.TestResult.Text = 'Key saved. Click Test to check it.'
    })
    $ui.KeyRemove.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        $label = (Get-AiEngineDef $u.Selected).Label
        $ok = [System.Windows.MessageBox]::Show($u.Window, "Remove the saved $label key from this PC?", 'Remove API key', 'YesNo', 'Question')
        if ($ok -ne 'Yes') { return }
        Remove-AiKey -Provider $u.Selected
        _SettingsRefreshLabels $u
        _SettingsShowEngine $u
    })
    $ui.Test.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        Start-SettingsEngineTest $u
    })
    $ui.TestCancel.Add_Click({
        param($sender, $eventArgs)
        $u = [System.Windows.Window]::GetWindow($sender).Tag
        if ($u.TestJob) { Stop-AiTurn $u.TestJob }
    })
    $ui.SettingsCancel.Add_Click({
        param($sender, $eventArgs)
        $win = [System.Windows.Window]::GetWindow($sender)
        $win.Close()
    })
    $ui.SettingsSave.Add_Click({
        param($sender, $eventArgs)
        $win = [System.Windows.Window]::GetWindow($sender)
        Save-SettingsDialog $win.Tag
        $win.Close()
    })
    $w.Add_Closing({
        param($sender, $eventArgs)
        if ($sender.Tag.TestJob) { Stop-AiTurn $sender.Tag.TestJob }
    })
    @{ Window = $w; Ui = $ui }
}

function Start-SettingsEngineTest {
    <# Runs the selected Engine's check in the background; the result lands in the AI section. #>
    param($Ui)
    if ($Ui.TestJob -or -not $Ui.Selected) { return }
    try {
        $req = New-AiTurnRequest -Settings $Ui.Data.Settings -Engine $Ui.Selected -Model $Ui.Model.Text.Trim() -Mode test
    } catch {
        $Ui.TestResult.Foreground = _SettingsBrush 'RedAlert'; $Ui.TestResult.Text = $_.Exception.Message; return
    }
    $Ui.Test.IsEnabled = $false
    $Ui.TestCancel.Visibility = 'Visible'
    $Ui.TestResult.Foreground = _SettingsBrush 'TextMuted'
    $Ui.TestResult.Text = 'Testing ' + (Get-AiEngineDef $Ui.Selected).Label + '...'
    $Ui.TestJob = Start-AiTurn -Request $req -TimeoutSec 60 -Context $Ui -OnComplete {
        param($Result, $u)
        # Runs on the UI thread; $u is this dialog's UI-state hashtable (passed as -Context).
        $u.TestJob = $null
        $u.Test.IsEnabled = [bool]$u.Selected
        $u.TestCancel.Visibility = 'Collapsed'
        switch ($Result.Status) {
            'ok'        { $u.TestResult.Foreground = _SettingsBrush 'GreenOk';   $u.TestResult.Text = 'Works. ' + $Result.Text }
            'cancelled' { $u.TestResult.Foreground = _SettingsBrush 'TextMuted'; $u.TestResult.Text = 'Test cancelled.' }
            default     { $u.TestResult.Foreground = _SettingsBrush 'RedAlert';  $u.TestResult.Text = $Result.Error }
        }
    }
}

function Save-SettingsDialog {
    <# Persists the engine choice and models to settings.json. Keys were already saved by "Save key". #>
    param($Ui)
    if ($Ui.Selected) { $Ui.Models[$Ui.Selected] = $Ui.Model.Text.Trim() }
    Set-AiConfig -Settings $Ui.Data.Settings -Engine $Ui.Selected -Models $Ui.Models
    Save-Settings $Ui.Data
    $Ui.Saved = $true
    if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
        $label = if ($Ui.Selected) { $Ui.Selected } else { 'none' }
        Write-TrueHireLog -Level INFO -Source 'Settings' -Message "AI engine set to $label."
    }
}

function Show-SettingsDialog {
    <# Opens Settings over the main window. Returns $true when the manager saved. #>
    param($Data)
    if (-not $Data) { $Data = $Script:ShellData }
    $built = New-SettingsWindow -Data $Data
    if ($Script:Shell) { $built.Window.Owner = $Script:Shell }
    [void]$built.Window.ShowDialog()
    if ($built.Ui.Saved -and (Get-Command Set-ShellStatus -ErrorAction SilentlyContinue)) { Set-ShellStatus 'Settings saved.' }
    $built.Ui.Saved
}
