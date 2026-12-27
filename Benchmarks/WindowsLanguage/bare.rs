// Optimized Rust control matching ../Windows/bare.cpp. Only the Compare
// runner's loopback URL and a dedicated, explicitly supplied data directory.
#![windows_subsystem = "windows"]

use std::{cell::OnceCell, env, path::PathBuf, rc::Rc};
use webview2_com::{
    CreateCoreWebView2ControllerCompletedHandler, CreateCoreWebView2EnvironmentCompletedHandler,
    Microsoft::Web::WebView2::Win32::*,
};
use windows::{
    core::{w, Error, Interface, Result, HSTRING, PCWSTR},
    Win32::{
        Foundation::*,
        System::{
            LibraryLoader::GetModuleHandleW,
            Ole::{OleInitialize, OleUninitialize},
        },
        UI::WindowsAndMessaging::*,
    },
};

unsafe extern "system" fn message(hwnd: HWND, event: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if event == WM_CLOSE {
        PostQuitMessage(0);
        return LRESULT(0);
    }
    DefWindowProcW(hwnd, event, wp, lp)
}

fn checked(result: Result<()>) -> Result<()> {
    if let Err(ref error) = result {
        unsafe { PostQuitMessage(error.code().0) };
    }
    result
}

// All WebView2 callbacks and window operations run on this one OLE thread.
// Keep the controller alive until WM_CLOSE, then release it before OleUninitialize.
unsafe fn run(url: HSTRING, data: HSTRING) -> Result<()> {
    let class = WNDCLASSW {
        hInstance: GetModuleHandleW(None)?.into(),
        lpfnWndProc: Some(message),
        lpszClassName: w!("Angl.Baseline"),
        ..Default::default()
    };
    if RegisterClassW(&class) == 0 {
        return Err(Error::from_thread());
    }
    let mut rect = RECT {
        left: 0,
        top: 0,
        right: 784,
        bottom: 485,
    };
    AdjustWindowRect(&mut rect, WS_OVERLAPPEDWINDOW, false)?;
    let hwnd = CreateWindowExW(
        WINDOW_EX_STYLE::default(),
        class.lpszClassName,
        w!("Baseline"),
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        0,
        0,
        rect.right - rect.left,
        rect.bottom - rect.top,
        None,
        None,
        Some(class.hInstance),
        None,
    )?;
    let _ = ShowWindow(hwnd, SW_SHOWDEFAULT);
    let owner = Rc::new(OnceCell::new());
    let slot = owner.clone();
    let ready = CreateCoreWebView2ControllerCompletedHandler::create(Box::new(
        move |status, controller| {
            checked(status.and_then(|_| {
                let controller = controller.ok_or(E_POINTER)?;
                let mut bounds = RECT::default();
                GetClientRect(hwnd, &mut bounds)?;
                controller.SetBounds(bounds)?;
                controller.SetIsVisible(true)?;
                controller.CoreWebView2()?.Navigate(&url)?;
                slot.set(controller).map_err(|_| Error::from(E_UNEXPECTED))
            }))
        },
    ));
    let environment =
        CreateCoreWebView2EnvironmentCompletedHandler::create(Box::new(move |status, base| {
            checked(status.and_then(|_| {
                let env: ICoreWebView2Environment10 = base.ok_or(E_POINTER)?.cast()?;
                let options = env.CreateCoreWebView2ControllerOptions()?;
                env.CreateCoreWebView2ControllerWithOptions(hwnd, &options, &ready)
            }))
        }));
    CreateCoreWebView2EnvironmentWithOptions(PCWSTR::null(), &data, None, &environment)?;
    let mut msg = MSG::default();
    while GetMessageW(&mut msg, None, 0, 0).0 > 0 {
        let _ = TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    if let Some(controller) = owner.get() {
        controller.Close()?;
    }
    drop(owner);
    DestroyWindow(hwnd)?;
    if msg.wParam.0 != 0 {
        return Err(E_FAIL.into());
    }
    Ok(())
}

fn main() -> Result<()> {
    let target = env::args().nth(1).unwrap_or_default();
    let folder = PathBuf::from(env::var_os("ANGL_PROFILE_DIR").unwrap_or_default());
    if !folder.is_absolute() || !target.starts_with("http://127.0.0.1:") || target.contains('@') {
        return Err(E_INVALIDARG.into());
    }
    unsafe {
        OleInitialize(None)?;
        let result = run(
            target.into(),
            HSTRING::from(folder.join("WebView2").as_os_str()),
        );
        OleUninitialize();
        result
    }
}
