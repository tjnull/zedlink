//! Windows AF_UNIX endpoints in an owner-only NTFS directory.
//! Never fall back to TCP when a socket or security descriptor is unavailable.
use socket2::{Domain, SockAddr, Socket, Type};
use std::{
    fs, io,
    net::TcpStream,
    os::windows::{ffi::OsStrExt, fs::MetadataExt},
    path::Path,
    ptr,
};
use windows_sys::Win32::{
    Foundation::{CloseHandle, LocalFree},
    Security::{
        Authorization::{GetNamedSecurityInfoW, SE_FILE_OBJECT},
        *,
    },
    System::Threading::{GetCurrentProcess, OpenProcessToken},
};

pub fn private(path: &Path) -> bool {
    if !path.is_absolute()
        || !fs::symlink_metadata(path).is_ok_and(|m| m.file_attributes() & 0x400 == 0)
    {
        return false;
    }
    let wide: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
    let mut descriptor = ptr::null_mut();
    let mut owner = ptr::null_mut();
    let mut acl = ptr::null_mut();
    let mut token = ptr::null_mut();
    // The descriptor owns both the owner SID and DACL up to LocalFree.
    // The fixed, pointer-aligned buffer holds TOKEN_USER plus a maximum-sized SID.
    unsafe {
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return false;
        }
        let mut user = [0usize; 64];
        let mut length = 0;
        let read = GetTokenInformation(
            token,
            TokenUser,
            user.as_mut_ptr().cast(),
            size_of_val(&user) as u32,
            &mut length,
        );
        CloseHandle(token);
        if read == 0
            || GetNamedSecurityInfoW(
                wide.as_ptr(),
                SE_FILE_OBJECT,
                OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                &mut owner,
                ptr::null_mut(),
                &mut acl,
                ptr::null_mut(),
                &mut descriptor,
            ) != 0
        {
            return false;
        }
        let sid = (*user.as_ptr().cast::<TOKEN_USER>()).User.Sid;
        let allowed = !owner.is_null()
            && !acl.is_null()
            && EqualSid(owner, sid) != 0
            && (*acl).AceCount > 0
            && (0..(*acl).AceCount).all(|index| {
                let mut raw = ptr::null_mut();
                if GetAce(acl, index.into(), &mut raw) == 0 {
                    return false;
                }
                let entry = raw.cast::<ACCESS_ALLOWED_ACE>();
                // Accept only ordinary allow entries for the process user.
                (*entry).Header.AceType == 0
                    && EqualSid(ptr::addr_of_mut!((*entry).SidStart).cast(), sid) != 0
            });
        LocalFree(descriptor);
        allowed
    }
}

fn address(path: &Path) -> io::Result<SockAddr> {
    if !path.parent().is_some_and(private) {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    SockAddr::unix(path)
}

// The standard stream wraps a connected Winsock handle for byte I/O only.
// No Internet socket is created, bound or dialed.
pub fn connect(path: &Path) -> io::Result<TcpStream> {
    let socket = Socket::new(Domain::UNIX, Type::STREAM, None)?;
    socket.connect(&address(path)?)?;
    Ok(socket.into())
}

pub fn bind(path: &Path) -> io::Result<Socket> {
    let socket = Socket::new(Domain::UNIX, Type::STREAM, None)?;
    socket.bind(&address(path)?)?;
    socket.listen(16)?;
    socket.set_nonblocking(true)?;
    Ok(socket)
}

pub fn is_endpoint(path: &Path) -> bool {
    // Windows represents AF_UNIX sockets as reparse points. Only ever unlink
    // the reserved socket name within an owner-only directory.
    path.parent().is_some_and(private)
        && fs::symlink_metadata(path)
            .is_ok_and(|m| !m.is_dir() && !m.is_symlink() && m.file_attributes() & 0x400 != 0)
}
